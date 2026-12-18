package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	apixv1 "k8s.io/apiextensions-apiserver/pkg/apis/apiextensions/v1"
	apixclient "k8s.io/apiextensions-apiserver/pkg/client/clientset/clientset"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/util/validation"
	"k8s.io/client-go/discovery"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/restmapper"
	"sigs.k8s.io/controller-runtime/pkg/envtest"
)

const (
	defaultChartRoot    = "/workspace"
	assetsDirectory     = "/opt/envtest"
	pythonDepsDirectory = "/opt/python-deps"
	apiFieldManager     = "universal-helm-chart-envtest"
	crdFieldManager     = "universal-helm-chart-envtest-crd-setup"
	requestTimeout      = 45 * time.Second
)

var (
	safeIdentifier = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9]{0,62}$`)
	safeExample    = regexp.MustCompile(`^(?:examples|tests/fixtures)/[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*$`)
	safeField      = regexp.MustCompile(`^[A-Za-z0-9_.\-\[\]\*]{1,256}$`)
	fieldSegment   = regexp.MustCompile(`\[[^\]\r\n]*\]`)
	arrayIndex     = regexp.MustCompile(`^\[[0-9]+\]$`)
	messageField   = regexp.MustCompile(`(^|[^A-Za-z0-9_-])(spec)(\.[A-Za-z0-9_-]+|\[[^\]\r\n]*\])*`)
	safeReasonCode = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9]{0,63}$`)
)

type preparedFixture struct {
	Name      string            `json:"name"`
	Namespace string            `json:"namespace"`
	Documents []json.RawMessage `json:"documents"`
}

type preparedPayload struct {
	CRDs     []json.RawMessage `json:"crds"`
	Fixtures []preparedFixture `json:"fixtures"`
}

type safeFinding struct {
	Reason string
	Field  string
	Code   int32
	Detail string
}

type runFailure struct {
	reason string
	field  string
}

func (failure runFailure) Error() string { return "envtest runner failed" }

func fail(reason, field string) error {
	return runFailure{reason: reason, field: field}
}

func main() {
	chartRoot := flag.String("chart-root", defaultChartRoot, "read-only chart checkout path")
	preflightOnly := flag.Bool("preflight-only", false, "resolve official CRDs and render fixtures without starting an API server")
	matureReleases := flag.Bool("mature-releases", false, "local envtest-only fallback to stable CRD releases at least 24 hours old")
	flag.Parse()
	if err := run(*chartRoot, *preflightOnly, *matureReleases); err != nil {
		var failure runFailure
		if errors.As(err, &failure) {
			printFailure(failure.reason, failure.field)
		} else {
			printFailure("InternalError", "runner")
		}
		os.Exit(1)
	}
}

func run(chartRoot string, preflightOnly, matureReleases bool) (result error) {
	payload, err := prepareInputs(chartRoot, matureReleases)
	if err != nil {
		return err
	}
	crds, err := requiredCRDs(payload)
	if err != nil {
		return err
	}
	if preflightOnly {
		objectCount := 0
		for _, fixture := range payload.Fixtures {
			objectCount += len(fixture.Documents)
		}
		fmt.Printf("[preflight] positive_examples=%d objects=%d required_crds=%d result=PASS\n", len(payload.Fixtures), objectCount, len(crds))
		return nil
	}

	// This harness is always a fresh local control plane. It does not read a
	// kubeconfig, honor USE_EXISTING_CLUSTER, or expose the API server port.
	_ = os.Unsetenv("KUBECONFIG")
	_ = os.Unsetenv("USE_EXISTING_CLUSTER")
	_ = os.Setenv("KUBEBUILDER_ATTACH_CONTROL_PLANE_OUTPUT", "false")
	useExistingCluster := false
	testEnv := &envtest.Environment{
		BinaryAssetsDirectory:    assetsDirectory,
		DownloadBinaryAssets:     false,
		UseExistingCluster:       &useExistingCluster,
		AttachControlPlaneOutput: false,
	}
	config, err := testEnv.Start()
	if err != nil {
		if stopErr := testEnv.Stop(); stopErr != nil {
			printFailure("ControlPlaneStop", "cleanup")
		}
		return fail("ControlPlaneStart", "controlPlane")
	}
	defer func() {
		if stopErr := testEnv.Stop(); stopErr != nil {
			printFailure("ControlPlaneStop", "cleanup")
			result = fail("ControlPlaneStop", "cleanup")
		}
	}()

	config.QPS = 100
	config.Burst = 200
	config.Timeout = requestTimeout
	coreClient, err := kubernetes.NewForConfig(config)
	if err != nil {
		return fail("ClientConfiguration", "client")
	}
	extClient, err := apixclient.NewForConfig(config)
	if err != nil {
		return fail("ClientConfiguration", "client")
	}
	dynamicClient, err := dynamic.NewForConfig(config)
	if err != nil {
		return fail("ClientConfiguration", "client")
	}

	namespaces, err := ensureNamespaces(coreClient, payload.Fixtures)
	if err != nil {
		return err
	}
	if err := installCRDs(extClient, crds); err != nil {
		return err
	}
	mapper, err := discoveryMapper(config)
	if err != nil {
		return fail("DiscoveryFailed", "apiResources")
	}

	checked := make([]checkedObject, 0)
	applyRejected := false
	for _, fixture := range payload.Fixtures {
		name := fixtureLogName(fixture.Name)
		fixtureRejected := false
		for index, raw := range fixture.Documents {
			object, err := decodeObject(raw)
			if err != nil {
				printObjectFailure(name, index, "unknown", safeFinding{Reason: "InvalidInput", Field: "object"})
				fixtureRejected = true
				applyRejected = true
				continue
			}
			kind := kindLogName(object.GetKind())
			mapping, err := mapper.RESTMapping(object.GroupVersionKind().GroupKind(), object.GroupVersionKind().Version)
			if err != nil {
				printObjectFailure(name, index, kind, safeFinding{Reason: "NoMatch", Field: "apiVersion"})
				fixtureRejected = true
				applyRejected = true
				continue
			}
			var resource dynamic.ResourceInterface = dynamicClient.Resource(mapping.Resource)
			if mapping.Scope.Name() == meta.RESTScopeNameNamespace {
				namespace := object.GetNamespace()
				if namespace == "" {
					namespace = fixture.Namespace
				}
				if len(validation.IsDNS1123Label(namespace)) != 0 {
					printObjectFailure(name, index, kind, safeFinding{Reason: "InvalidInput", Field: "metadata.namespace"})
					fixtureRejected = true
					applyRejected = true
					continue
				}
				object.SetNamespace(namespace)
				resource = dynamicClient.Resource(mapping.Resource).Namespace(namespace)
			}
			objectName := object.GetName()
			if objectName == "" {
				printObjectFailure(name, index, kind, safeFinding{Reason: "InvalidInput", Field: "metadata.name"})
				fixtureRejected = true
				applyRejected = true
				continue
			}
			body, err := json.Marshal(object.Object)
			if err != nil {
				printObjectFailure(name, index, kind, safeFinding{Reason: "InvalidInput", Field: "object"})
				fixtureRejected = true
				applyRejected = true
				continue
			}
			checked = append(checked, checkedObject{
				Resource:  mapping.Resource,
				Scope:     mapping.Scope.Name(),
				Namespace: object.GetNamespace(),
				Name:      objectName,
				Kind:      kind,
				Fixture:   name,
				Index:     index,
			})
			patchOptions := metav1.PatchOptions{
				FieldManager:    apiFieldManager,
				DryRun:          []string{metav1.DryRunAll},
				FieldValidation: metav1.FieldValidationStrict,
			}
			if _, err := resource.Patch(context.Background(), objectName, types.ApplyPatchType, body, patchOptions); err != nil {
				for _, finding := range safeAPIErrorFindings(err) {
					printObjectFailure(name, index, kind, finding)
				}
				fixtureRejected = true
				applyRejected = true
			}
		}
		result := "PASS"
		if fixtureRejected {
			result = "FAIL"
		}
		fmt.Printf("[dry-run] example=%s objects=%d mode=server,strict result=%s\n", name, len(fixture.Documents), result)
	}

	if err := assertNotPersisted(dynamicClient, checked); err != nil {
		return err
	}
	if applyRejected {
		return fail("ApplyRejected", "object")
	}
	fmt.Printf("[persistence] checked=%d example-resources=none namespace-count=%d crd-count=%d\n", len(checked), len(namespaces), len(crds))
	fmt.Printf("[api-dry-run] ALL POSITIVE FIXTURES PASSED count=%d\n", len(payload.Fixtures))
	return nil
}

// launcherEnv is a closed allowlist for the Python fixture launcher. It
// deliberately does not inherit the runner's ambient environment (including
// credentials or cluster-selection variables): PYTHONPATH is fixed to the
// read-only dependency mount staged by run.sh at /opt/python-deps, where the
// hash-pinned requirements are installed, so `import yaml` in
// tests/api_dry_run.py resolves without any host site-packages.
func launcherEnv() []string {
	return []string{
		"PATH=/opt/helm:/usr/local/bin:/usr/bin:/bin",
		"HOME=/tmp",
		"TMPDIR=/tmp",
		"PYTHONDONTWRITEBYTECODE=1",
		"PYTHONPATH=" + pythonDepsDirectory,
		"PYTHONUNBUFFERED=1",
		"HELM_CACHE_HOME=/tmp/helm/cache",
		"HELM_CONFIG_HOME=/tmp/helm/config",
		"HELM_DATA_HOME=/tmp/helm/data",
	}
}

func prepareInputs(chartRoot string, matureReleases bool) (preparedPayload, error) {
	chartRoot, err := filepath.Abs(chartRoot)
	if err != nil {
		return preparedPayload{}, fail("InvalidInput", "chartRoot")
	}
	script := filepath.Join(chartRoot, "tests", "api_dry_run.py")
	args := []string{script, "--prepare-json"}
	if matureReleases {
		args = append(args, "--mature-releases")
	}
	command := exec.Command("python3", args...)
	command.Dir = chartRoot
	command.Env = launcherEnv()
	var stdout bytes.Buffer
	command.Stdout = &stdout
	command.Stderr = os.Stderr
	if err := command.Run(); err != nil {
		return preparedPayload{}, fail("PreparationFailed", "fixtures")
	}
	var payload preparedPayload
	decoder := json.NewDecoder(bytes.NewReader(stdout.Bytes()))
	decoder.UseNumber()
	if err := decoder.Decode(&payload); err != nil {
		return preparedPayload{}, fail("InvalidInput", "preparedJson")
	}
	if err := decoder.Decode(&struct{}{}); err != io.EOF {
		return preparedPayload{}, fail("InvalidInput", "preparedJson")
	}
	if len(payload.Fixtures) == 0 {
		return preparedPayload{}, fail("InvalidInput", "fixtures")
	}
	for _, fixture := range payload.Fixtures {
		if fixture.Name == "" || len(fixture.Documents) == 0 || len(validation.IsDNS1123Label(fixture.Namespace)) != 0 {
			return preparedPayload{}, fail("InvalidInput", "fixture")
		}
	}
	return payload, nil
}

func requiredCRDs(payload preparedPayload) ([]apixv1.CustomResourceDefinition, error) {
	available := make(map[string]apixv1.CustomResourceDefinition, len(payload.CRDs))
	for _, raw := range payload.CRDs {
		var crd apixv1.CustomResourceDefinition
		if err := json.Unmarshal(raw, &crd); err != nil || crd.Kind != "CustomResourceDefinition" || crd.Spec.Group == "" || crd.Spec.Names.Kind == "" || crd.Name == "" {
			return nil, fail("InvalidInput", "crd")
		}
		key := crdKey(crd.Spec.Group, crd.Spec.Names.Kind)
		if _, exists := available[key]; exists {
			return nil, fail("DuplicateCRD", "spec.group")
		}
		available[key] = crd
	}
	needed := make(map[string]apixv1.CustomResourceDefinition)
	for _, fixture := range payload.Fixtures {
		for _, raw := range fixture.Documents {
			object, err := decodeObject(raw)
			if err != nil {
				return nil, fail("InvalidInput", "object")
			}
			gvk := object.GroupVersionKind()
			if crd, ok := available[crdKey(gvk.Group, gvk.Kind)]; ok {
				needed[crd.Name] = crd
			}
		}
	}
	result := make([]apixv1.CustomResourceDefinition, 0, len(needed))
	for _, crd := range needed {
		result = append(result, crd)
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Name < result[j].Name })
	return result, nil
}

func ensureNamespaces(client kubernetes.Interface, fixtures []preparedFixture) ([]string, error) {
	namespaces := map[string]struct{}{}
	for _, fixture := range fixtures {
		if len(validation.IsDNS1123Label(fixture.Namespace)) != 0 {
			return nil, fail("InvalidInput", "metadata.namespace")
		}
		namespaces[fixture.Namespace] = struct{}{}
		for _, raw := range fixture.Documents {
			object, err := decodeObject(raw)
			if err != nil {
				return nil, fail("InvalidInput", "object")
			}
			if namespace := object.GetNamespace(); namespace != "" {
				if len(validation.IsDNS1123Label(namespace)) != 0 {
					return nil, fail("InvalidInput", "metadata.namespace")
				}
				namespaces[namespace] = struct{}{}
			}
		}
	}
	ordered := make([]string, 0, len(namespaces))
	for namespace := range namespaces {
		ordered = append(ordered, namespace)
	}
	sort.Strings(ordered)
	for _, namespace := range ordered {
		_, err := client.CoreV1().Namespaces().Create(context.Background(), &corev1.Namespace{
			ObjectMeta: metav1.ObjectMeta{Name: namespace},
		}, metav1.CreateOptions{FieldManager: apiFieldManager, FieldValidation: metav1.FieldValidationStrict})
		if err != nil && !apierrors.IsAlreadyExists(err) {
			for _, finding := range safeAPIErrorFindings(err) {
				printFailure(finding.Reason, finding.Field)
			}
			return nil, fail("NamespaceSetup", "metadata.namespace")
		}
	}
	fmt.Printf("[namespace] established=%d\n", len(ordered))
	return ordered, nil
}

func installCRDs(client apixclient.Interface, crds []apixv1.CustomResourceDefinition) error {
	ctx := context.Background()
	api := client.ApiextensionsV1().CustomResourceDefinitions()
	for index := range crds {
		crd := crds[index].DeepCopy()
		_, err := api.Create(ctx, crd, metav1.CreateOptions{FieldManager: crdFieldManager, FieldValidation: metav1.FieldValidationStrict})
		if err != nil && !apierrors.IsAlreadyExists(err) {
			for _, finding := range safeAPIErrorFindings(err) {
				printFailure(finding.Reason, finding.Field)
			}
			return fail("CRDSetup", "spec")
		}
	}
	deadline := time.Now().Add(180 * time.Second)
	for time.Now().Before(deadline) {
		pending := 0
		for index := range crds {
			current, err := api.Get(ctx, crds[index].Name, metav1.GetOptions{})
			if err != nil {
				pending++
				continue
			}
			established := false
			for _, condition := range current.Status.Conditions {
				if condition.Type == apixv1.Established && condition.Status == apixv1.ConditionTrue {
					established = true
					break
				}
			}
			if !established {
				pending++
			}
		}
		if pending == 0 {
			fmt.Printf("[crd-install] established=%d required-only=true\n", len(crds))
			return nil
		}
		time.Sleep(250 * time.Millisecond)
	}
	return fail("CRDNotEstablished", "status.conditions")
}

func discoveryMapper(config *rest.Config) (meta.RESTMapper, error) {
	client, err := discovery.NewDiscoveryClientForConfig(config)
	if err != nil {
		return nil, err
	}
	resources, err := restmapper.GetAPIGroupResources(client)
	if err != nil {
		return nil, err
	}
	return restmapper.NewDiscoveryRESTMapper(resources), nil
}

type checkedObject struct {
	Resource  schema.GroupVersionResource
	Scope     meta.RESTScopeName
	Namespace string
	Name      string
	Kind      string
	Fixture   string
	Index     int
}

func assertNotPersisted(client dynamic.Interface, objects []checkedObject) error {
	for _, object := range objects {
		if object.Resource.Group == "apiextensions.k8s.io" && object.Kind == "CustomResourceDefinition" || object.Kind == "Namespace" {
			continue
		}
		var resource dynamic.ResourceInterface = client.Resource(object.Resource)
		if object.Scope == meta.RESTScopeNameNamespace {
			resource = client.Resource(object.Resource).Namespace(object.Namespace)
		}
		_, err := resource.Get(context.Background(), object.Name, metav1.GetOptions{})
		if apierrors.IsNotFound(err) {
			continue
		}
		if err != nil {
			for _, finding := range safeAPIErrorFindings(err) {
				printObjectFailure(object.Fixture, object.Index, object.Kind, finding)
			}
			return fail("PersistenceCheck", "metadata.name")
		}
		printObjectFailure(object.Fixture, object.Index, object.Kind, safeFinding{Reason: "Persisted", Field: "metadata.name"})
		return fail("PersistenceCheck", "metadata.name")
	}
	return nil
}

func decodeObject(raw json.RawMessage) (*unstructured.Unstructured, error) {
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	var object map[string]any
	if err := decoder.Decode(&object); err != nil || len(object) == 0 {
		return nil, fail("InvalidInput", "object")
	}
	u := &unstructured.Unstructured{Object: object}
	if u.GetAPIVersion() == "" || u.GetKind() == "" || u.GetName() == "" {
		return nil, fail("InvalidInput", "metadata")
	}
	return u, nil
}

func safeAPIErrorFindings(err error) []safeFinding {
	var apiStatus apierrors.APIStatus
	if !errors.As(err, &apiStatus) {
		return []safeFinding{{Reason: "RequestFailed", Field: "unavailable"}}
	}
	status := apiStatus.Status()
	if status.Details == nil || len(status.Details.Causes) == 0 {
		return []safeFinding{{
			Reason: safeStatusReasonForStatus(string(status.Reason), status.Code),
			Field:  safeFieldFromMessage(status.Message),
			Code:   status.Code,
			Detail: safeInternalErrorDetail(status.Code, status.Message),
		}}
	}
	findings := make([]safeFinding, 0, len(status.Details.Causes))
	for _, cause := range status.Details.Causes {
		findings = append(findings, safeFinding{
			Reason: safeCauseReason(string(cause.Type)),
			Field:  safeFieldName(cause.Field),
			Code:   status.Code,
		})
	}
	return findings
}

func safeInternalErrorDetail(code int32, message string) string {
	if code < 500 {
		return ""
	}
	message = strings.ToLower(message)
	switch {
	case strings.Contains(message, "managedfields"), strings.Contains(message, "fieldmanager"), strings.Contains(message, "field manager"):
		return "FieldManagement"
	case strings.Contains(message, "strict decoding"), strings.Contains(message, "decode"), strings.Contains(message, "json"):
		return "Decode"
	case strings.Contains(message, "conversion"), strings.Contains(message, "convert"):
		return "Conversion"
	case strings.Contains(message, "admission"):
		return "Admission"
	case strings.Contains(message, "etcd"), strings.Contains(message, "storage"):
		return "Storage"
	case strings.Contains(message, "timeout"), strings.Contains(message, "deadline"):
		return "Timeout"
	case strings.Contains(message, "failed to create typed patch object"):
		return "PatchObjectBuild"
	case strings.Contains(message, "failed to apply"):
		return "PatchApply"
	case strings.Contains(message, "failed to merge"):
		return "PatchMerge"
	case strings.Contains(message, "patch"):
		return "PatchProcessing"
	default:
		return "Unclassified"
	}
}

func safeFieldFromMessage(message string) string {
	match := messageField.FindStringSubmatch(message)
	if len(match) < 3 {
		return "unavailable"
	}
	fieldStart := strings.Index(match[0], match[2])
	if fieldStart < 0 {
		return "unavailable"
	}
	return safeFieldName(match[0][fieldStart:])
}

func safeStatusReasonForStatus(reason string, code int32) string {
	if safe := safeStatusReason(reason); safe != "ApiError" {
		return safe
	}
	switch code {
	case 400:
		return "BadRequest"
	case 401:
		return "Unauthorized"
	case 403:
		return "Forbidden"
	case 404:
		return "NotFound"
	case 405:
		return "MethodNotAllowed"
	case 409:
		return "Conflict"
	case 410:
		return "Gone"
	case 413:
		return "RequestEntityTooLarge"
	case 415:
		return "UnsupportedMediaType"
	case 422:
		return "Invalid"
	case 429:
		return "TooManyRequests"
	case 500:
		return "InternalError"
	case 501:
		return "NotImplemented"
	case 503:
		return "ServiceUnavailable"
	case 504:
		return "Timeout"
	default:
		return "ApiError"
	}
}

func safeStatusReason(reason string) string {
	switch reason {
	case "BadRequest", "Invalid", "NotFound", "Forbidden", "Conflict", "AlreadyExists", "Timeout", "TooManyRequests", "ServiceUnavailable", "InternalError", "Unauthorized":
		return reason
	default:
		return "ApiError"
	}
}

func safeCauseReason(reason string) string {
	switch reason {
	case "FieldValueInvalid", "FieldValueRequired", "FieldValueForbidden", "FieldValueNotFound", "FieldValueDuplicate", "FieldValueNotSupported", "FieldValueTypeInvalid", "FieldManagerConflict":
		return reason
	default:
		return "FieldError"
	}
}

func safeFieldName(field string) string {
	if field == "" {
		return "unavailable-empty"
	}
	for _, mapField := range []string{".matchLabels", ".labels", ".annotations"} {
		if mapIndex := strings.Index(field, mapField); mapIndex >= 0 {
			field = field[:mapIndex+len(mapField)] + "[*]"
			break
		}
	}
	for _, segment := range fieldSegment.FindAllString(field, -1) {
		if !arrayIndex.MatchString(segment) {
			field = strings.Replace(field, segment, "[*]", 1)
		}
	}
	if len(field) > 256 {
		return "unavailable-too-long"
	}
	if !safeField.MatchString(field) {
		return "unavailable-characters"
	}
	return field
}

func printObjectFailure(fixture string, index int, kind string, finding safeFinding) {
	if finding.Code > 0 {
		fmt.Fprintf(os.Stderr, "[api-error] example=%s doc_index=%d kind=%s reason=%s code=%d field=%s",
			fixtureLogName(fixture), index, kindLogName(kind), finding.Reason, finding.Code, finding.Field)
		if finding.Detail != "" {
			fmt.Fprintf(os.Stderr, " detail=%s", finding.Detail)
		}
		fmt.Fprintln(os.Stderr)
		return
	}
	fmt.Fprintf(os.Stderr, "[api-error] example=%s doc_index=%d kind=%s reason=%s field=%s\n",
		fixtureLogName(fixture), index, kindLogName(kind), finding.Reason, finding.Field)
}

func printFailure(reason, field string) {
	if !safeReasonCode.MatchString(reason) {
		reason = "InternalError"
	}
	fmt.Fprintf(os.Stderr, "[envtest] FAIL reason=%s field=%s\n", reason, safeFieldName(field))
}

func kindLogName(kind string) string {
	if safeIdentifier.MatchString(kind) {
		return kind
	}
	return "unknown"
}

func fixtureLogName(name string) string {
	if len(name) <= 256 && safeExample.MatchString(name) {
		for _, segment := range strings.Split(name, "/") {
			if segment == "." || segment == ".." {
				return "unknown"
			}
		}
		return name
	}
	return "unknown"
}

func crdKey(group, kind string) string { return group + "\x00" + kind }
