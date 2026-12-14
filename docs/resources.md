# Kubernetes Resources Inventory

Exact inventory of every Kubernetes built-in API and CRD **the chart can render**. Template authors must use these `apiVersion`/`kind` pairs verbatim. Scope column matters for the cluster-scoped opt-in gate (`global.allowClusterScopedResources: true`).

This is a *render* inventory, not an installation promise: the chart ships no `crds/` directory and installs no operators, ingress controllers, Gateway API CRDs, `Gateway`/`GatewayClass` objects, or StorageClasses. For every CRD-backed section below, the matching CRDs and controller must already exist on the platform (see the prerequisites table in [`../README.md`](../README.md)); the chart only emits the custom resources you enable in values. Built-in kinds (§1) need no CRDs but do need a cluster at or above the chart's `kubeVersion` (`>=1.25.0-0`).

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

Chart renders Routes only, and only when a route is defined under `apps.*.routes.*` (presence-enables; no `enabled:` flag). It never renders `Gateway`/`GatewayClass` and installs no Gateway API CRDs. Validation is fail-loud at render time (see §10): every route requires a non-empty `parentRefs` list with a literal `name` per entry, exactly one of native `rules:` (non-empty, each rule with `backendRefs`) or the `port:` shorthand, and only fields appropriate to the route kind — unknown fields/kinds, `ref`+`name` backends, and unresolvable `service.ref` backends are rejected. What rendering cannot check is that the named Gateway exists on the platform: that remains a cluster-side `Accepted` status question. Before enabling any route, the platform must provide:

- the Gateway API CRDs in the channel each kind below requires (`v1alpha2` kinds come from the experimental/alpha channel) and a Gateway controller programmed against them;
- a `GatewayClass` and at least one `Gateway` whose listeners match the `name`/`namespace`/`sectionName` referenced in `parentRefs` (compare [`examples/gateway-api/`](../examples/gateway-api/), whose `parentRefs` point at pre-existing Gateways in `gateway-system`; the example only proves the rendering);
- whatever cross-namespace policy your controller requires when `parentRefs` or backends reference objects outside the Route's namespace — check the Route's status conditions/reasons in the cluster rather than assuming acceptance.

| Kind | apiVersion | Status notes | Rendered from |
|---|---|---|---|
| HTTPRoute | `gateway.networking.k8s.io/v1` | GA (Gateway API v1.0+) | `apps.*.routes.http.<name>` |
| GRPCRoute | `gateway.networking.k8s.io/v1` | GA since Gateway API v1.1 | `apps.*.routes.grpc.<name>` |
| TCPRoute | `gateway.networking.k8s.io/v1alpha2` | alpha channel required | `apps.*.routes.tcp.<name>` |
| UDPRoute | `gateway.networking.k8s.io/v1alpha2` | alpha channel required | `apps.*.routes.udp.<name>` |
| TLSRoute | `gateway.networking.k8s.io/v1alpha2` | alpha channel required | `apps.*.routes.tls.<name>` |

Common structure: `parentRefs[] {name, namespace, sectionName, group?, kind?, port?}`, `hostnames[]`, `rules[]`. HTTPRoute rules: `matches[] {path{type,value}, headers, queryParams}`, `filters[]`, `backendRefs[] {group?,kind?,name,port,weight}` (+ optional `timeouts`, `sessionPersistence` in newer channel versions — passed through untouched). GRPCRoute rules allow `matches[]`, `filters[]`, `backendRefs[]` only — `timeouts` and `sessionPersistence` are HTTP-only and rejected for `GRPCRoute`. Chart shorthands: `port:` infers default backendRef to the app's automatic/explicit service port name; `service.ref` resolves logical services.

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

- `./tests/run-tests.sh` executes `helm lint` and `helm template` for every `examples/<name>/values.yaml`, then checks the rendered documents with the local Python harness in `tests/` (`tests/checks.py`, structural assertions from each `checks.yaml`, including security sanity checks). Examples carrying `renderFailureMessage` must fail rendering with exactly that message. This fast gate needs `python3` + PyYAML and does not access a cluster.
- The separate `api-dry-run` job in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs on push/PR in an ephemeral kind cluster inside a dedicated DinD service. Its repository allowlist uses these canonical upstream sources: `kubernetes-sigs/gateway-api` (experimental bundle), `cert-manager/cert-manager`, `external-secrets/external-secrets`, `bitnami/sealed-secrets`, `kedacore/keda`, `prometheus-operator/prometheus-operator`, `cilium/cilium`, and `argoproj/argo-cd`. It selects each source's latest stable release, logs the source/tag/digest, verifies release-asset SHA-256 digests (and GitHub source identities for tagged raw CRDs), then installs CRDs and the required test namespaces. It renders every positive example and uses `kubectl apply --server-side --dry-run=server --validate=strict`; the result count must equal the rendered object count. On a batch failure the harness repeats each document as an individual strict server dry-run and reports only the document index, a re-validated kind, and a fixed failure category (never raw stderr or rendered values); the batch failure remains authoritative even if every individual document passes. The generic `example.io/v1 ExampleResource` passthrough example uses one local test-only CRD.
- Only CRDs and test namespaces are persisted in the ephemeral cluster. No integration controller, conversion webhook, chart workload, or application Service is installed; there is no application traffic or target-cluster access. CRDs declaring webhook conversion are checked explicitly: resources requiring conversion away from the storage version fail the job rather than being skipped or treated as successful. The job validates API-server schema/admission against its selected kind version and the fetched CRD versions, not operator behavior/status or compatibility with a particular target cluster.
- Local envtest gate (separate from `./tests/run-tests.sh` and not run by CI): `tests/envtest/run.sh` is the canonical entry point — deliberately no `Containerfile` is maintained for it; three staged, disposable (`--rm`) rootless Podman containers are sufficient, sharing only a temporary scratch directory that is removed on exit. Invoke with `./tests/envtest/run.sh` for the full gate, or `./tests/envtest/run.sh --preflight-only` to resolve the official CRDs and render the positive fixtures without starting an API server; it requires Linux/amd64 and rootless Podman and rejects a root user. Stage 1 (digest-pinned Go image) runs `go test` (including the regression pinning the Python launcher's fixed `/opt/python-deps` import path and its closed, credential-free environment) and builds the runner; stage 2 (digest-pinned Python image) fetches the SHA-256-verified envtest/Helm assets from `tests/envtest/assets.lock.json` and installs `tests/envtest/requirements.lock` (hash-pinned, binary-only) into the staged dependency directory; stage 3 (same pinned Python image) mounts the chart read-only plus the staged assets, Helm, and dependencies at `/opt/envtest`, `/opt/helm`, and `/opt/python-deps`, and runs the Go runner, which invokes `tests/api_dry_run.py --prepare-json` with exactly that fixed `PYTHONPATH=/opt/python-deps` and no ambient credentials or cluster-selection environment. The full mode starts a fresh ephemeral local control plane (no kubeconfig or existing cluster), installs only the CRDs the positive examples reference, server-side-applies every rendered document with strict validation as a dry run, and asserts the example resources were not persisted (the setup namespaces and CRDs excepted). Coverage is API-server schema/admission only: no controller, conversion webhook, chart workload, application traffic, or target-cluster access.
- Chart-level template validations (in `templates/_validation.tpl`, `templates/_routes.tpl`, and the other helpers) abort rendering with `universal-app: …` messages for the conditions they check — including the strict Gateway-route contract in §2 (required `parentRefs`, `rules` xor `port` shorthand, resolvable backend refs, kind-appropriate fields), pinned by the `route-*` negative examples and the `gateway-route-*` positive examples under [`examples/`](../examples/). These render-time guards complement, but do not replace, API-server admission or controller-level checks.
- [`values.schema.json`](../values.schema.json) ships with the chart and is applied by Helm to the values you pass (`helm lint`/`template`/`install`/`upgrade`): top-level keys and `global` are strict, while app-level and operator-native structures (escape hatches `overrides`, `patches`, `extraObjects`, raw specs) stay open-ended. A typo at a strict level fails before any manifest renders.

There is no `kubeconform` or other offline schema-catalog step. The API job pins the DinD and kind node images by digest, verifies kind/kubectl binaries by SHA-256, and hashes each dynamically selected CRD source. CRD versions intentionally follow latest stable upstream releases and are logged per run; a release younger than 24 hours fails closed. This is a moving-input compatibility check, not a reproducible snapshot of one fixed CRD catalog. The workflow dependencies and release-source details are in `.github/workflows/ci.yml` and `tests/api_dry_run.py`.

## 11. Version compatibility matrix

| Chart consumes | Minimum K8s | Note |
|---|---|---|
| batch/v1 Job/CronJob | 1.21+ | CronJob GA |
| policy/v1 PDB | 1.21+ | PDB v1 GA |
| autoscaling/v2 HPA | 1.23+ | HPA v2 GA |
| networking.k8s.io/v1 Ingress pathType | 1.19+ | GA |
| Gateway API v1 HTTPRoute | 1.25+ | GW API 1.0 |
| CronJob timeZone | 1.27+ | field ignored by older apiservers |
