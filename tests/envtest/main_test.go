package main

import (
	"encoding/json"
	"strings"
	"testing"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/apimachinery/pkg/util/validation/field"
)

func TestAPIErrorDiagnosticsExposeOnlySafeFieldAndReason(t *testing.T) {
	secret := "test-secret-must-not-appear"
	err := apierrors.NewInvalid(
		schema.GroupKind{Group: "v1", Kind: "Secret"},
		secret,
		field.ErrorList{field.Invalid(field.NewPath("data", "token"), secret, "invalid value "+secret)},
	)
	findings := safeAPIErrorFindings(err)
	encoded, marshalErr := json.Marshal(findings)
	if marshalErr != nil {
		t.Fatal("could not serialize sanitized findings")
	}
	if strings.Contains(string(encoded), secret) {
		t.Fatal("sanitized API diagnostics included object data or server message")
	}
	if len(findings) != 1 || findings[0].Reason != "FieldValueInvalid" || findings[0].Field != "data.token" || findings[0].Code != 422 {
		t.Fatalf("unexpected sanitized field/reason: %#v", findings)
	}
	if safeFieldName("spec.password\n"+secret) != "unavailable-characters" {
		t.Fatal("unsafe field path passed log validation")
	}
	if got := safeFieldName(`spec.ingress[0].toEndpoints[0].matchLabels[tenant/sensitive]`); got != "spec.ingress[0].toEndpoints[0].matchLabels[*]" {
		t.Fatalf("dynamic map key was not redacted from a field path: %q", got)
	}
	if got := safeFieldName("spec.nodeSelector.matchLabels.kubernetes.io/os"); got != "spec.nodeSelector.matchLabels[*]" {
		t.Fatalf("flattened label key was not redacted from a field path: %q", got)
	}
}

func TestSafeAPIErrorFindingsUsesHTTPStatusWhenReasonIsUnknown(t *testing.T) {
	secret := "response-message-must-not-appear"
	err := &apierrors.StatusError{ErrStatus: metav1.Status{
		Status:  metav1.StatusFailure,
		Code:    422,
		Reason:  metav1.StatusReason("untrusted-reason"),
		Message: secret,
	}}
	findings := safeAPIErrorFindings(err)
	encoded, marshalErr := json.Marshal(findings)
	if marshalErr != nil {
		t.Fatal("could not serialize sanitized status")
	}
	if strings.Contains(string(encoded), secret) {
		t.Fatal("sanitized API status included its message")
	}
	if len(findings) != 1 || findings[0].Reason != "Invalid" || findings[0].Code != 422 || findings[0].Field != "unavailable" {
		t.Fatalf("unexpected sanitized status diagnostic: %#v", findings)
	}
}

func TestSafeInternalErrorDetailUsesOnlyFixedCategories(t *testing.T) {
	secret := "request-value-must-not-appear"
	err := &apierrors.StatusError{ErrStatus: metav1.Status{
		Status:  metav1.StatusFailure,
		Code:    500,
		Reason:  metav1.StatusReasonInternalError,
		Message: "Internal error occurred: failed to apply patch containing " + secret,
	}}
	findings := safeAPIErrorFindings(err)
	encoded, marshalErr := json.Marshal(findings)
	if marshalErr != nil {
		t.Fatal("could not serialize sanitized internal-error diagnostic")
	}
	if strings.Contains(string(encoded), secret) {
		t.Fatal("sanitized API diagnostic included its message")
	}
	if len(findings) != 1 || findings[0].Detail != "PatchApply" || findings[0].Code != 500 {
		t.Fatalf("unexpected fixed-category internal error: %#v", findings)
	}
}

func TestSafeFieldFromAPIMessageRedactsDynamicPathValues(t *testing.T) {
	secret := "tenant-secret-value"
	message := "Internal error occurred while processing spec.ingress[0].matchLabels[" + secret + "]: invalid field"
	if got := safeFieldFromMessage(message); got != "spec.ingress[0].matchLabels[*]" {
		t.Fatalf("unexpected sanitized field path: %q", got)
	}
}

func TestRequiredCRDsSelectsOnlyReferencedCustomKinds(t *testing.T) {
	payload := preparedPayload{
		CRDs: []json.RawMessage{
			json.RawMessage(`{"apiVersion":"apiextensions.k8s.io/v1","kind":"CustomResourceDefinition","metadata":{"name":"widgets.sample.io"},"spec":{"group":"sample.io","names":{"kind":"Widget"}}}`),
			json.RawMessage(`{"apiVersion":"apiextensions.k8s.io/v1","kind":"CustomResourceDefinition","metadata":{"name":"unused.sample.io"},"spec":{"group":"sample.io","names":{"kind":"Unused"}}}`),
		},
		Fixtures: []preparedFixture{{
			Name:      "sample",
			Namespace: "demo-ns",
			Documents: []json.RawMessage{json.RawMessage(`{"apiVersion":"sample.io/v1","kind":"Widget","metadata":{"name":"widget"}}`)},
		}},
	}
	crds, err := requiredCRDs(payload)
	if err != nil {
		t.Fatal("required CRD selection failed")
	}
	if len(crds) != 1 || crds[0].Name != "widgets.sample.io" {
		t.Fatalf("expected only the referenced CRD; got %d entries", len(crds))
	}
}

func TestFixtureLogNameExposesOnlySafeRepositoryRelativeIDs(t *testing.T) {
	for _, name := range []string{
		"examples/basic",
		"examples/overlay/base",
		"tests/fixtures/runtime/overlay-dev",
	} {
		if got := fixtureLogName(name); got != name {
			t.Fatalf("safe fixture ID %q was not retained: %q", name, got)
		}
	}
	for _, name := range []string{
		"../../etc/passwd",
		"examples/../private",
		"examples/unsafe name",
		"examples/fixture\nvalue",
		"customer/fixture",
	} {
		if got := fixtureLogName(name); got != "unknown" {
			t.Fatalf("unsafe fixture ID %q was exposed: %q", name, got)
		}
	}
}

func TestSafeStatusReasonUsesClosedSet(t *testing.T) {
	if got := safeStatusReason(string(metav1.StatusReasonInvalid)); got != "Invalid" {
		t.Fatalf("expected recognized API reason, got %q", got)
	}
	if got := safeStatusReason("password=do-not-log"); got != "ApiError" {
		t.Fatalf("unrecognized reason was not replaced: %q", got)
	}
}

// The Python launcher (tests/api_dry_run.py) imports yaml, which run.sh
// installs hash-pinned into the read-only /opt/python-deps mount. A
// plausible-but-wrong launcher env either omits PYTHONPATH (relying on the
// runner's ambient env, which a closed command.Env would drop) or inherits
// ambient values/credentials. This regression pins the independent oracle:
// exactly the fixed allowlist, with PYTHONPATH=/opt/python-deps, and no
// ambient sentinel leaking through any key or value.
func TestLauncherEnvUsesFixedPythonDepsAndDropsAmbientEnv(t *testing.T) {
	const sentinel = "ambient-sentinel-must-not-leak"
	t.Setenv("PATH", "/tmp/"+sentinel)
	t.Setenv("PYTHONPATH", "/tmp/"+sentinel)
	t.Setenv("HELM_CACHE_HOME", "/tmp/"+sentinel)
	t.Setenv("KUBECONFIG", "/tmp/"+sentinel)
	t.Setenv("AWS_SECRET_ACCESS_KEY", sentinel)
	t.Setenv("GITHUB_TOKEN", sentinel)

	env := launcherEnv()
	got := make(map[string]string, len(env))
	for _, entry := range env {
		key, value, found := strings.Cut(entry, "=")
		if !found || key == "" {
			t.Fatalf("launcher env entry is not KEY=value: %q", entry)
		}
		if strings.Contains(value, sentinel) {
			t.Fatalf("launcher env leaked ambient value for key %s", key)
		}
		if _, duplicate := got[key]; duplicate {
			t.Fatalf("launcher env contains duplicate key %s", key)
		}
		got[key] = value
	}
	if got["PYTHONPATH"] != "/opt/python-deps" {
		t.Fatalf("PYTHONPATH must be the fixed staged deps path /opt/python-deps, got %q", got["PYTHONPATH"])
	}
	for _, forbidden := range []string{"KUBECONFIG", "AWS_SECRET_ACCESS_KEY", "GITHUB_TOKEN"} {
		if _, present := got[forbidden]; present {
			t.Fatalf("launcher env must not pass ambient key %s", forbidden)
		}
	}
	expected := map[string]string{
		"PATH":                    "/opt/helm:/usr/local/bin:/usr/bin:/bin",
		"HOME":                    "/tmp",
		"TMPDIR":                  "/tmp",
		"PYTHONDONTWRITEBYTECODE": "1",
		"PYTHONPATH":              "/opt/python-deps",
		"PYTHONUNBUFFERED":        "1",
		"HELM_CACHE_HOME":         "/tmp/helm/cache",
		"HELM_CONFIG_HOME":        "/tmp/helm/config",
		"HELM_DATA_HOME":          "/tmp/helm/data",
	}
	if len(got) != len(expected) {
		t.Fatalf("launcher env must be exactly the closed allowlist (%d entries), got %d entries", len(expected), len(got))
	}
	for key, want := range expected {
		if got[key] != want {
			t.Fatalf("launcher env[%s] = %q, want %q", key, got[key], want)
		}
	}
}
