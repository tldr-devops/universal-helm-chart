# Kubernetes Resources Inventory

Inventory of Kubernetes built-in APIs and CRD-backed resources **the chart can render**. Template authors must use these `apiVersion`/`kind` pairs verbatim. Scope column matters for the cluster-scoped opt-in gate (`global.allowClusterScopedResources: true`). This is not a promise that every target cluster serves or accepts every listed API.

This is a *render* inventory, not an installation promise: the chart ships no `crds/` directory and does not install operators, Gateway API CRDs, `Gateway`/`GatewayClass` objects, or StorageClasses. A CRD and (where reconciliation is needed) its controller are prerequisites only when you opt into the corresponding custom resource. Built-in kinds (§1) need no CRDs. `Chart.yaml` declares `kubeVersion: ">=1.25.0-0"`; this is Helm's chart compatibility constraint, not an automatic check of a target cluster's APIs, CRDs, or controllers. The chart performs no live cluster checks during ordinary rendering.

## 1. Built-in core APIs (no CRDs required)

| Kind | apiVersion | Scope | Used by chart feature | Key fields rendered |
|---|---|---|---|---|
| ConfigMap | `v1` | Namespaced | `apps.*.configs`, root `configMaps:` | `data`, `binaryData`, `immutable` |
| Secret | `v1` | Namespaced | *not generated* (documented target of operators) | — |
| Service | `v1` | Namespaced | automatic Service (`ports.*.servicePort`), `apps.*.services`, root `services:`; headless for StatefulSet `serviceName` | `type`, `clusterIP`, `ports[]` (`name`,`port`,`targetPort`,`protocol`,`nodePort`,`appProtocol`), `externalName`, `selector`, `publishNotReadyAddresses`, `sessionAffinity`, `externalTrafficPolicy`, `ipFamilies`, `internalTrafficPolicy`, `allocateLoadBalancerNodePorts`, `loadBalancerClass` |
| ServiceAccount | `v1` | Namespaced | `apps.*.serviceAccount`, root `serviceAccounts:` | `automountServiceAccountToken`, `imagePullSecrets`, `secrets`, annotations |
| PersistentVolumeClaim | `v1` | Namespaced | root + app-local `persistentVolumeClaims:`, implicit PVCs from mounts | `accessModes`, `storageClassName`, `volumeMode`, `resources.requests.storage`, `dataSource`, `dataSourceRef`, `selector`, `volumeName` |
| Pod | `v1` | Namespaced | `type: Pod`; pod template of all workloads | full PodSpec |
| Deployment | `apps/v1` | Namespaced | `type: Deployment` (default) | `replicas`, `selector`, `template`, `strategy` (`RollingUpdate`: `maxUnavailable`,`maxSurge`; or `Recreate`), `minReadySeconds`, `revisionHistoryLimit`, `progressDeadlineSeconds` |
| StatefulSet | `apps/v1` | Namespaced | `type: StatefulSet` | `replicas`, `serviceName`, `podManagementPolicy` (`OrderedReady`/`Parallel`), `updateStrategy` (`rollingUpdate.partition`, `maxUnavailable`), `persistentVolumeClaimRetentionPolicy`, `revisionHistoryLimit`, `minReadySeconds`, `volumeClaimTemplates[]` |
| DaemonSet | `apps/v1` | Namespaced | `type: DaemonSet` | `updateStrategy` (`rollingUpdate.maxUnavailable`, `maxSurge`), `minReadySeconds`, `revisionHistoryLimit` |
| Job | `batch/v1` | Namespaced | `type: Job` | `backoffLimit`, `completions`, `parallelism`, `completionMode`, `ttlSecondsAfterFinished`, `activeDeadlineSeconds`, `suspend`, `manualSelector`, `backoffLimitPerIndex`, `maxFailedIndexes` |
| CronJob | `batch/v1` | Namespaced | `type: CronJob` | `schedule`, `timeZone` (K8s ≥1.27), `concurrencyPolicy` (`Allow`/`Forbid`/`Replace`), `startingDeadlineSeconds`, `suspend`, `successfulJobsHistoryLimit`, `failedJobsHistoryLimit`, embedded `jobTemplate.spec` |
| NetworkPolicy | `networking.k8s.io/v1` | Namespaced | `apps.*.networkPolicies`, shorthand, root `networkPolicies:` | `policyTypes` (`Ingress`/`Egress`), `ingress[]` (`from[]`: `podSelector`/`namespaceSelector`/`ipBlock{cidr,except}`; `ports[]`: `port`,`endPort`,`protocol`), `egress[]` |
| PodDisruptionBudget | `policy/v1` | Namespaced | `apps.*.disruptionBudget` | exactly one of `minAvailable` / `maxUnavailable` (int or `%`), `unhealthyPodEvictionPolicy` (K8s ≥1.26) |
| HorizontalPodAutoscaler | `autoscaling/v2` | Namespaced | `autoscaling.type: HPA` | `scaleTargetRef`, `minReplicas`, `maxReplicas`, `metrics[]` (`Resource{cpu,memory}`, `Pods`, `Object`, `External`, `ContainerResource`), `behavior.scaleUp/scaleDown` |
| Role | `rbac.authorization.k8s.io/v1` | Namespaced | `rbac.roles:` | `rules[]` (`apiGroups`,`resources`,`verbs`,`resourceNames`,`nonResourceURLs`) |
| RoleBinding | `rbac.authorization.k8s.io/v1` | Namespaced | `rbac.roleBindings:` | `roleRef{apiGroup,kind,name}`, `subjects[]` (`kind`,`name`,`namespace`,`apiGroup`) |
| ClusterRole | `rbac.authorization.k8s.io/v1` | **Cluster** 🔒 | `rbac.clusterRoles:` | same as Role |
| ClusterRoleBinding | `rbac.authorization.k8s.io/v1` | **Cluster** 🔒 | `rbac.clusterRoleBindings:` | same as RoleBinding |

🔒 = cluster-scoped → requires explicit opt-in.

## 2. Gateway API (CRD, installed separately — opt-in)

Chart renders Routes only, and only when a route is defined under `apps.*.routes.*` (presence-enables; no `enabled:` flag). It never renders `Gateway`/`GatewayClass` and installs no Gateway API CRDs. Template validation is fail-loud at render time (see §10). Rendering does not establish that the referenced Gateway exists or that the Route is accepted; inspect status on the target cluster. To use routes, the platform needs:

- the Gateway API CRDs that serve the API versions below, and a Gateway controller that implements the route kinds you use. API version and CRD installation channel are separate: TCPRoute, UDPRoute, and TLSRoute use `gateway.networking.k8s.io/v1`, but their CRDs must still be included in the appropriate experimental bundle for the chosen Gateway API release. A cluster with only `v1alpha2`-served CRDs is not compatible; upgrade the external CRDs and controller before enabling these route kinds;
- a `GatewayClass` and at least one `Gateway` whose listeners match the `name`/`namespace`/`sectionName` referenced in `parentRefs` (compare [`examples/gateway-api/`](../examples/gateway-api/), whose `parentRefs` point at pre-existing Gateways in `gateway-system`; the example only proves the rendering);
- whatever cross-namespace policy your controller requires when `parentRefs` or backends reference objects outside the Route's namespace — check the Route's status conditions/reasons in the cluster rather than assuming acceptance.

| Kind | apiVersion | Status notes | Rendered from |
|---|---|---|---|
| HTTPRoute | `gateway.networking.k8s.io/v1` | GA (Gateway API v1.0+) | `apps.*.routes.http.<name>` |
| GRPCRoute | `gateway.networking.k8s.io/v1` | GA since Gateway API v1.1 | `apps.*.routes.grpc.<name>` |
| TCPRoute | `gateway.networking.k8s.io/v1` | CRD is in the release's appropriate experimental bundle; controller support is external | `apps.*.routes.tcp.<name>` |
| UDPRoute | `gateway.networking.k8s.io/v1` | CRD is in the release's appropriate experimental bundle; controller support is external | `apps.*.routes.udp.<name>` |
| TLSRoute | `gateway.networking.k8s.io/v1` | CRD is in the release's appropriate experimental bundle; controller support is external | `apps.*.routes.tls.<name>` |

Common structure: `parentRefs[] {name, namespace, sectionName, group?, kind?, port?}`, `hostnames[]`, `rules[]`. HTTPRoute rules: `matches[] {path{type,value}, headers, queryParams}`, `filters[]`, `backendRefs[] {group?,kind?,name,port,weight}` (+ optional `timeouts`, `sessionPersistence` in newer channel versions — passed through untouched). GRPCRoute rules allow `matches[]`, `filters[]`, `backendRefs[]` only — `timeouts` and `sessionPersistence` are HTTP-only and rejected for `GRPCRoute`. Chart shorthands: `port:` infers default backendRef to the app's automatic/explicit service port name; `service.ref` resolves logical services.

For all five Route kinds, the chart emits `gateway.networking.k8s.io/v1`. This is the served GVK version, not a claim that every Route CRD is in the standard installation bundle: TCPRoute, UDPRoute, and TLSRoute still require the appropriate experimental CRDs for the selected Gateway API release. Clusters whose CRDs serve only `v1alpha2` are incompatible with these rendered objects. Upgrade the external CRDs and ensure the controller implements the selected kinds before enabling them. Rendering alone does not establish CRD admission or controller support.

## 3. External Secrets Operator (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| ExternalSecret | `external-secrets.io/v1` *(default; `global.externalSecrets.apiVersion` can target older installed ESO CRDs)* | Namespaced | `apps.*.secrets.*.externalSecret`, root `externalSecrets:` |
| SecretStore | `external-secrets.io/v1` *(same `global.externalSecrets.apiVersion` setting)* | Namespaced | root `secretStores:` |
| ClusterSecretStore | `external-secrets.io/v1` *(same `global.externalSecrets.apiVersion` setting)* | **Cluster** 🔒 | root `clusterSecretStores:` |

ExternalSecret key fields: `refreshInterval`, `secretStoreRef{name,kind}`, `target{name,creationPolicy,deletionPolicy,template}`, `data[]{secretKey, remoteRef{key,property,version,conversionStrategy}}`, `dataFrom[]`.

## 4. Sealed Secrets (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| SealedSecret | `bitnami.com/v1alpha1` | Namespaced | `apps.*.secrets.*.sealedSecret`, root `sealedSecrets:` |

Key fields: `encryptedData` (map — only encrypted blobs allowed), `template{metadata, type, immutable}`.

## 5. cert-manager (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| Certificate | `cert-manager.io/v1` | Namespaced | `certificates:` |
| Issuer | `cert-manager.io/v1` | Namespaced | `issuers:` (optional) |
| ClusterIssuer | `cert-manager.io/v1` | **Cluster** 🔒 | `clusterIssuers:` (optional) |

Certificate key fields: `secretName`, `dnsNames[]`, `issuerRef{name,kind,group}`, `duration`, `renewBefore`, `commonName`, `subject`, `privateKey`, `usages`.

## 6. KEDA (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| ScaledObject | `keda.sh/v1alpha1` | Namespaced | `autoscaling.type: KEDA` |

Key fields: `scaleTargetRef{name,kind,apiVersion}`, `minReplicaCount`, `maxReplicaCount`, `pollingInterval`, `cooldownPeriod`, `advanced{horizontalPodAutoscalerConfig{behavior}}, triggers[]{type,...}`. Chart maps `minReplicas→minReplicaCount`, `maxReplicas→maxReplicaCount`.

## 7. Prometheus Operator (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| ServiceMonitor | `monitoring.coreos.com/v1` | Namespaced | `monitoring.metrics.port` shorthand, `monitoring.serviceMonitors:` |
| PodMonitor | `monitoring.coreos.com/v1` | Namespaced | `monitoring.podMonitors:` |
| PrometheusRule | `monitoring.coreos.com/v1` | Namespaced | `monitoring.prometheusRules:` |

ServiceMonitor: `namespaceSelector`, `selector` (chart injects stable labels of the referenced service), `endpoints[] {port,path,scheme,interval,scrapeTimeout,honorLabels,tlsConfig,bearerTokenFile,relabelings[],metricRelabelings[]}`. PodMonitor: `podTargetLabels`, `podMetricsEndpoints[]`. PrometheusRule: `groups[]{name,interval,rules[]{alert,expr,for,labels,annotations},record}`.

## 8. Cilium (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| CiliumNetworkPolicy | `cilium.io/v2` | Namespaced | `ciliumNetworkPolicies:` (root) and app-level |
| CiliumClusterwideNetworkPolicy | `cilium.io/v2` | **Cluster** 🔒 | `ciliumClusterwideNetworkPolicies:` |

Rendered mostly native per plan §37 (`endpointSelector`, `ingress[]`, `egress[]`, `specs[]`, `nodeSelector`); no re-abstraction of Cilium's API.

## 9. Argo CD (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| Application | `argoproj.io/v1alpha1` | Namespaced | `argocd.applications:` |
| ApplicationSet | `argoproj.io/v1alpha1` | Namespaced | `argocd.applicationSets:` |

Kept native (`spec.project/source/destination/syncPolicy`, generator specs) per plan §41; chart adds only naming/labels/metadata normalization.

## 10. Validation & schema tooling (what the current gate actually does)

Only the following is claimed, because it is what the checked-in files do today:

- `./tests/run-tests.sh` uses `tests/_discover_fixtures.py` to recursively discover single-file fixtures and base/overlay cases under `examples/` and `tests/fixtures/` (when present). Positive fixtures run `helm lint`, `helm template`, and structural assertions from their `checks.yaml` via `tests/checks.py` (or a YAML parse/non-empty-document check when no checks file exists). Negative fixtures carrying `renderFailureMessage` must fail rendering with that expected message. Each overlay case passes its base and overlay values files together. This local chart gate needs Helm, `python3`, and PyYAML; it does not access a cluster.
- The separate `api-dry-run` job in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs on push/PR in an ephemeral kind cluster inside a dedicated DinD service. Its repository allowlist includes canonical upstream sources for Gateway API, cert-manager, External Secrets Operator, Sealed Secrets, KEDA, Prometheus Operator, Cilium, and Argo CD. With `--mature-releases`, it selects the newest stable release when that release is at least 24 hours old; otherwise it selects the newest stable release at least 24 hours old from the bounded first page of 100 official releases. If no qualifying release is found on that page, selection fails closed; it never silently bypasses the age requirement. Selected source/tag and artifact digests are logged, and release-asset SHA-256 digests (and GitHub source identities for tagged raw CRDs) are verified before required CRDs and test namespaces are installed. This option is supported in API dry-run, preflight, and JSON-preparation modes; without it the default latest-release path is unchanged. Recursive fixture discovery excludes negative examples (`renderFailureMessage`); the job validates every discovered positive fixture using strict server-side dry-run. The overall shell fixture suite contains 86 fixtures: 53 positive and 33 negative. The GitHub workflow has not yet been run on the current unpushed commit. On batch failure the harness repeats each document individually and reports sanitized diagnostics; the batch failure remains authoritative even if every individual document passes. The generic `example.io/v1 ExampleResource` passthrough case uses one local test-only CRD.
- Upstream CRD bundles may include valid top-level non-CRD Kubernetes objects; these are safely identified in source logs and skipped, never installed. A top-level `List` is treated as one non-CRD object and its `items` are never expanded. YAML parsing remains strict, and CRDs still fail closed on malformed structure, unsupported API version, disallowed group, or absence of required CRDs. The offline regression is `python3 tests/api_dry_run.py --self-test-crd-bundle-filtering`.
- `tests/runtime_kind_smoke.sh` is present, but runtime kind smoke has not been executed on the current tree. Its checked-in lifecycle procedure is not evidence of install, upgrade, rollback, uninstall, readiness, endpoints, or application traffic having been exercised. The external GitHub Actions workflow on the current tree also remains pending.
- The API dry-run persists only the required CRDs and setup namespaces; it does not install integration controllers or conversion webhooks, and does not exercise operator behavior/status or a target cluster. Resources requiring conversion away from CRD storage version fail rather than being skipped. The runtime smoke creates workload resources temporarily in its isolated test namespace and removes that namespace during cleanup. Neither check establishes compatibility with a particular target cluster.
- Local envtest gate (separate from `./tests/run-tests.sh` and not run by CI): `tests/envtest/run.sh` is the entry point; no `Containerfile` is maintained. It uses three staged disposable (`--rm`) rootless Podman containers sharing a temporary scratch directory removed on exit. Invoke `./tests/envtest/run.sh` for the full gate, or `./tests/envtest/run.sh --preflight-only` to resolve official CRDs and render positive fixtures without starting an API server. It requires Linux/amd64, rootless Podman, and a non-root caller. Stage 1 uses the digest-pinned Go image, a bounded 2 GiB executable `/go-tmp` tmpfs for Go test/build, and runs `go test` plus runner build. Stage 2 uses the digest-pinned Python image to fetch SHA-256-verified envtest/Helm assets from `tests/envtest/assets.lock.json` and install the hash-pinned, binary-only `tests/envtest/requirements.lock` dependencies. Stage 3 uses one bounded 512 MiB executable `/opt` tmpfs, copies in the verified runner, Helm, envtest assets, and Python dependencies from no-exec scratch mounts, then executes the runner. The runner invokes `tests/api_dry_run.py --prepare-json` with fixed `PYTHONPATH=/opt/python-deps` and a closed environment without ambient credentials or cluster-selection variables. Full mode starts a fresh local control plane (no kubeconfig or existing cluster), installs only CRDs referenced by positive fixtures, performs strict server-side apply dry-runs, and asserts example resources were not persisted (setup namespaces and CRDs excepted). Coverage is API-server schema/admission only; no controller, conversion webhook, chart workload, application traffic, or target-cluster access. Latest dated local snapshot (2026-12-19): `./tests/envtest/run.sh --mature-releases` passed all 53/53 positive fixtures under strict server-side apply dry-run using mature CRD selection and the current Route v1 templates; 425 persistence checks confirmed no example resources persisted, with only 1 setup namespace and 19 required CRDs. This is a local envtest result, not a GitHub CI run or target-cluster test, and it starts no controllers or application traffic. The run-time CRD source selection and version limitations described above still apply.
- Chart-level template validations (in `templates/_validation.tpl`, `templates/_routes.tpl`, and the other helpers) abort rendering with `universal-app: …` messages for the conditions they check — including the strict Gateway-route contract in §2 (required `parentRefs`, `rules` xor `port` shorthand, resolvable backend refs, kind-appropriate fields), pinned by the `route-*` negative examples and the `gateway-route-*` positive examples under [`examples/`](../examples/). These render-time guards complement, but do not replace, API-server admission or controller-level checks.
- [`values.schema.json`](../values.schema.json) ships with the chart and is applied by Helm to the values you pass (`helm lint`/`template`/`install`/`upgrade`): top-level keys and `global` are strict, while app-level and operator-native structures (escape hatches `overrides`, `patches`, `extraObjects`, raw specs) stay open-ended. A typo at a strict level fails before any manifest renders.

There is no `kubeconform` or other offline schema-catalog step in the current workflow. The API job pins its kind node image to Kubernetes `v1.37.0` by digest, verifies kind/kubectl binaries by SHA-256, and hashes each dynamically selected CRD source. CRD inputs are selected from upstream stable releases at run time using the 24-hour mature-release policy described above, and source/tag/digest data is logged per run. This is an API-server validation sample against fetched inputs, not a compatibility guarantee for a target cluster, controller, or every upstream release; it is not a reproducible snapshot of one fixed CRD catalog. CI also runs the limited nginx Deployment lifecycle smoke described above, not a Gateway/controller integration test. Workflow details are in `.github/workflows/ci.yml` and `tests/api_dry_run.py`.

## 11. Kubernetes/API validation boundaries

| Evidence / prerequisite | Compatibility fact | Boundary |
|---|---|---|
| Chart minimum ([`Chart.yaml`](../Chart.yaml)) | `kubeVersion: ">=1.25.0-0"` | Helm's chart constraint; it does not establish that every API or field is served by a target cluster. |
| CI API sample ([`.github/workflows/ci.yml`](../.github/workflows/ci.yml)) | The API dry-run creates kind with Kubernetes node image `v1.37.0` (digest-pinned). | One CI validation sample, not the chart's minimum or a tested compatibility range. Its CRD inputs are moving latest-stable releases, so it is not a full compatibility guarantee. |
| Built-in field floors (§1) | CronJob `timeZone`: Kubernetes ≥1.27; PDB `unhealthyPodEvictionPolicy`: Kubernetes ≥1.26. | These optional fields need server support when supplied; see the inventory in §1 for rendered APIs and fields. |
| Optional CRDs/controllers (§§2–9) | Install the required CRDs and, where reconciliation is needed, the corresponding controller separately. | No integration or operator-version support is promised. The API inventory describes what the chart renders, not installed-version compatibility or controller behavior. |

For a manual, read-only API-availability check, render the resources to an inventory and use [`tools/check-prereqs.py`](../tools/check-prereqs.py) with an explicit `--context` and `--inventory`; it intentionally does not use the current kubectl context implicitly. It checks API availability only, not operator health, named objects, or runtime behavior.
