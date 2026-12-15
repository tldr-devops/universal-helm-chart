# Universal Application Helm Chart

[![CI](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/ci.yml/badge.svg)](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/ci.yml)
[![Release](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/release.yml/badge.svg)](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/release.yml)

A single, dependency-free Helm chart for describing and deploying **arbitrary application stacks** on Kubernetes — from one small container to complex multi-component systems — without forking the chart.

- **Helm (client):** `>=3.8.0`
- **Kubernetes (cluster):** `>=1.25.0-0` (chart `kubeVersion` in [`Chart.yaml`](Chart.yaml); the chart itself is `1.0.0` in this checkout)
- **License:** Apache-2.0

From a local checkout (the chart is the repository root; use the extracted directory name instead if you unpacked a package):

```console
helm install my-release . -f my-values.yaml --namespace apps --create-namespace
```

Install a released version from GitHub Container Registry (OCI). Always pin `--version` to an exact released chart version — the tag without the leading `v`:

```console
helm registry login ghcr.io            # a GitHub token with read:packages, if the package is private
helm show chart oci://ghcr.io/tldr-devops/charts/universal-app --version <pinned-version>
helm install my-release oci://ghcr.io/tldr-devops/charts/universal-app \
  --version <pinned-version> -f my-values.yaml --namespace apps --create-namespace
```

`<pinned-version>` is a placeholder: use the exact `Chart.yaml` version of a published release (for example `1.0.0` only after the corresponding `v1.0.0` tag has been published by the release workflow in §15). Do not omit `--version`: Helm then resolves the latest version the registry returns. See §13 for render, upgrade, rollback, and diagnosis commands.

**Start from a runnable example:** [`examples/deployment/values.yaml`](examples/deployment/values.yaml) is a single installable Deployment (nginx plus its automatic Service) that renders and installs from a checkout root with `-f examples/deployment/values.yaml` — the end-to-end walkthrough (render first, then install) is §18, and the full example catalogue with per-example prerequisites is §17. Every example there is exercised by `./tests/run-tests.sh` (§14).

### Prerequisites: chart vs platform

Nothing below the first group is installed by this chart. The chart declares no subchart dependencies and ships no `crds/` directory; it only renders the objects you enable in values.

**Chart / client side (needed to render or install):**

| Requirement | Notes |
|---|---|
| Helm `>=3.8.0` | For local renders a checkout or extracted chart directory; for OCI, a Helm 3.x registry client (`helm registry login`). |
| Your values file(s) | The chart defaults render no workloads (`apps: {}`); presence of keys enables resources (§1, §13). |
| Registry access (OCI installs only) | Network access to `ghcr.io`, and pull rights if the package is private. The private-by-default caveat is in §15. |
| Image pull access | Every `image:` you reference must be pullable by the cluster; attach pull secrets (`global.imagePullSecrets` or app-level, §4) for private images. |

**Cluster / platform side (pre-installed by the platform, only for features you enable):**

| Feature you enable | Platform prerequisite | If it is missing |
|---|---|---|
| Any workload | Kubernetes `>=1.25.0-0`, a target namespace, and RBAC allowing your identity to create/update the kinds you enable | Install/API errors at apply time; Helm still renders. |
| PVCs from shorthand, `mounts.pvc.size`, or `volumeClaimTemplates` | A default StorageClass, or the `storageClass` you name (a provisioner must back it). `global.storageClass: "-"` is documented in [`docs/values.md`](docs/values.md) as disabling defaulting. | PVCs stay `Pending`. |
| `routes:` (Gateway API, opt-in) | Gateway API CRDs covering every kind you use (see §7 and [`docs/resources.md`](docs/resources.md) §2), plus a pre-created `GatewayClass` and `Gateway`; the chart creates neither. | Routes render but are not `Accepted`, or the API server rejects them if the CRDs are absent. |
| ExternalSecrets, SealedSecrets, cert-manager, KEDA, Prometheus Operator, Cilium, Argo CD objects | The corresponding CRDs and operator/controller for that feature only ([`docs/resources.md`](docs/resources.md) §§3–9). | Objects render but nothing reconciles them (or apply fails without the CRD). |
| Cluster-scoped kinds (`ClusterRole`, `ClusterIssuer`, `ClusterSecretStore`, …) | `global.allowClusterScopedResources: true` **and** cluster-level RBAC for your identity | Rendering fails with an explicit message until the opt-in is set (§12, [`docs/values.md`](docs/values.md)). |

For development of the chart itself (not needed to install it), the test gate additionally needs `bash`, `python3`, and PyYAML for `tests/checks.py` (§14).

---

## 1. Philosophy

**Application-centric.** Everything that belongs to one logical component lives in one place:

```yaml
apps:
  api:
    image: ghcr.io/example/api:1.4
    services:
      main: {}
    routes:
      http:
        public:
          hostnames: [api.example.com]
          port: http
    monitoring:
      metrics:
        port: metrics
```

…not scattered across `deployments:`, `services:`, `routes:` and `serviceMonitors:` sections.

**Kubernetes-first.** The primary API mirrors Kubernetes concepts (workload types, PodSpec fields, Service ports, Gateway API routes). Docker Compose support is an isolated *frontend* under a separate `compose:` namespace that normalizes into the same internal model.

**Progressive disclosure.**

| Level | You write |
|---|---|
| Simple | `apps: {api: {image: ghcr.io/example/api:1.0}}` |
| Intermediate | + `replicas`, `ports`, `env`, `resources` |
| Advanced | + `containers:`, init containers, probes, `overrides:`, `patches:`, `extraObjects:` |

**Presence means enabled.** A resource exists because its dictionary key exists — there are no `enabled: true/false` flags for named resources. Absence means disabled.

**Escape hatches instead of forks.** Anything not modeled explicitly stays reachable via `overrides:` (deep-merged into a generated object), `patches:` (release-level JSON Merge Patch / JSON6902), and `extraObjects:` (raw manifests). Advanced Kubernetes never requires modifying the chart.

**Safe defaults.** Containers default to hardened security contexts (`allowPrivilegeEscalation: false`, drop `ALL` capabilities). No plaintext secrets in the values API: use existing Secrets, External Secrets Operator, Sealed Secrets, or any operator via `extraObjects`. Cluster-scoped resources require explicit opt-in (`global.allowClusterScopedResources: true`).

---

## 2. Core model

`apps.<name>` = **one Kubernetes workload / Pod template**, not one container.

```yaml
apps:
  frontend: {}          # Deployment (default)
  api: {}               # Deployment
  worker: {}            # Deployment
  migration:
    type: Job           # Job
```

A workload may contain: an implicit main container *or* explicit `containers:` (+ `initContainers:`), Services, Gateway routes, configs, secrets, mounts/PVCs, autoscaling, monitoring, policies and app-local `extraObjects`.

Inheritance chain (later wins):

```text
hardcoded chart defaults → global → apps.<name> → container/resource-specific → overrides → patches
```

Merge semantics are two layers — do not conflate them:

1. **Helm values coalescing (your files).** Later sources win: chart defaults (`values.yaml`) ← each `-f` file in the order given ← `--set` flags. Maps deep-merge key by key (`env:` is a map, so one key can be overridden while siblings survive); scalars replace; **lists replace wholesale** — `command`, `args`, `envFrom`, `tolerations`, `topologySpreadConstraints`, `imagePullSecrets`, `extraObjects`, and `patches` are never appended or merged by index. To add one entry in an overlay file, repeat the whole list there.
2. **Chart-internal inheritance (after coalescing).** `global` → `apps.<name>` → container/resource-specific → `overrides` → `patches`. This is also per-field: e.g. `global.env` deep-merges into container `env` per key and `resources`/`securityContext`/`nodeSelector` merge as maps, whereas app-level `tolerations`, `topologySpreadConstraints`, `imagePullSecrets`, and `affinity` replace the `global` value when set on the app. Treat any specific field's behaviour as something to confirm in the rendered output (`helm template`, §13); [`docs/values.md`](docs/values.md) lists the cases that matter.

A `merge` patch follows JSON Merge Patch rules (lists replace); a `json6902` patch cannot address array elements — replace the whole list with a `merge` patch instead (§9).

### Naming and labels

Deterministic names:

```text
<release>-<app>              workload, automatic Service, app-local PVC named "data" → <release>-<app>-data
<release>-<app>-<resource>   every other related resource
```

Generated resources carry standard labels (`app.kubernetes.io/name`, `/instance`, `/version`, `/managed-by: Helm`, `/component`, `/part-of`). Workload selectors use only stable labels (`name` + `instance`) and never change across upgrades.

---

## 3. Workloads

Supported types: `Deployment` (default), `StatefulSet`, `DaemonSet`, `Job`, `CronJob`, `Pod`.
Workload-specific keys live directly inside the app:

```yaml
apps:
  api:
    type: Deployment
    replicas: 3
    strategy: {type: RollingUpdate, rollingUpdate: {maxUnavailable: 0, maxSurge: 1}}
    minReadySeconds: 5
    revisionHistoryLimit: 5
    progressDeadlineSeconds: 600

  postgres:
    type: StatefulSet
    serviceName: headless          # auto-created headless Service if omitted
    podManagementPolicy: Parallel
    updateStrategy: {type: RollingUpdate}
    volumeClaimTemplates:
      data: {size: 10Gi}

  node-agent:
    type: DaemonSet
    updateStrategy: {type: RollingUpdate}

  migration:
    type: Job
    backoffLimit: 3
    completions: 1
    parallelism: 1
    ttlSecondsAfterFinished: 3600

  cleanup:
    type: CronJob
    schedule: "0 3 * * *"
    timeZone: Europe/Warsaw
    concurrencyPolicy: Forbid
    successfulJobsHistoryLimit: 3
    failedJobsHistoryLimit: 3

  toolbox:
    type: Pod
    restartPolicy: Never
    image: alpine:3.22
    command: [sleep, infinity]
```

Common PodSpec fields sit directly under the app: `serviceAccountName`, `automountServiceAccountToken`, `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints`, `priorityClassName`, `runtimeClassName`, `schedulerName`, `terminationGracePeriodSeconds`, `dnsPolicy`, `dnsConfig`, `hostAliases`, `hostNetwork/hostPID/hostIPC`, `securityContext`, `imagePullSecrets`, `restartPolicy` (Pod/CronJob), `enableServiceLinks`, … Unmodeled fields go through `overrides.pod`.

## 4. Containers

Single-container shorthand (implicit main container named after the app):

```yaml
apps:
  api:
    image: ghcr.io/example/api:1.2.3     # or image: {repository: ..., tag: ..., digest: ..., pullPolicy: ...}
    command: [/app/server]
    args: [--port=8080]
    ports:
      http: 8080                          # scalar shorthand
      metrics:
        containerPort: 9090
        servicePort: 9090                 # requests an automatic Service
    env:
      LOG_LEVEL: info                     # scalar
      DATABASE_PASSWORD:
        secret: {ref: database, key: password}
    envFrom:
      - config: {ref: environment}
      - secret: {ref: database}
    mounts:
      config: {path: /etc/app/config.yaml, config: {ref: application, key: config.yaml}}
      data: {path: /data, pvc: {size: 10Gi}}
    resources: {requests: {cpu: 100m, memory: 128Mi}}
    probes:
      liveness: {httpGet: {path: /healthz, port: http}, initialDelaySeconds: 10}
    securityContext: {}
```

Multi-container mode — `containers:` and implicit-container fields are mutually exclusive (validated):

```yaml
apps:
  api:
    containers:
      api:   {image: example/api:1.4, ports: {http: 8080}, mounts: {shared: {path: /data}}}
      envoy: {image: envoyproxy/envoy:v1.35, ports: {proxy: 10000}, mounts: {shared: {path: /data, readOnly: true}}}
    initContainers:
      migration: {image: example/api:1.4, command: [/app/migrate]}
    volumes:
      shared: {emptyDir: {}}
```

Images: compact `repo:tag` string or structured `{repository, tag, digest, pullPolicy}`; `digest` wins over `tag`; `global.imageRegistry` prefixes registries where possible; `global.imagePullSecrets` applies to all pods.

## 5. Ports & Services

`ports.<name>.servicePort` generates one automatic Service `<release>-<app>` exposing all such ports. Explicit Services give full control (`ClusterIP`, `NodePort`, `LoadBalancer`, `ExternalName`, headless) plus raw spec passthrough:

```yaml
apps:
  api:
    services:
      main:
        type: ClusterIP
        ports:
          http: {port: 80, targetPort: http}
      metrics:
        ports:
          metrics: {port: 9090, targetPort: metrics}
```

## 6. Configs, secrets & storage

App-local `configs:` generate ConfigMaps; root-level `configMaps:` serve shared ones. App-local `secrets:` group logical secret outcomes backed by operators — no plaintext generation:

```yaml
apps:
  api:
    configs:
      environment: {data: {LOG_LEVEL: info}}
    secrets:
      database:
        externalSecret:
          secretStoreRef: {name: production, kind: ClusterSecretStore}
          data:
            password: {remoteRef: {key: production/database, property: password}}
      token:
        sealedSecret: {encryptedData: {TOKEN: AgB...}}

externalSecrets:
  shared-secret: {...}          # root-level shared ExternalSecrets
sealedSecrets:
  shared-token: {...}
certificates:
  api: {secretName: api-tls, dnsNames: [api.example.com], issuerRef: {name: letsencrypt, kind: ClusterIssuer}}
```

Storage: root `persistentVolumeClaims:` shorthand (`{size, storageClass, accessMode}`), StatefulSet `volumeClaimTemplates`, unified `mounts:` (PVC / ConfigMap / Secret / emptyDir → Volume + VolumeMount automatically), advanced canonical `volumes:` map.

## 7. Traffic

**Gateway API Routes**: `HTTPRoute`, `GRPCRoute` (`gateway.networking.k8s.io/v1`), `TCPRoute`, `UDPRoute`, `TLSRoute` (`gateway.networking.k8s.io/v1alpha2`). The chart creates no Gateways/GatewayClasses — Routes attach to existing Gateways via `parentRefs`. Shorthand infers the backend from `port:`; advanced mode keeps native `rules:`.

Gateway routes are opt-in by presence: adding any entry under `apps.<name>.routes.{http,grpc,tcp,udp,tls}` renders that Route and nothing else; omitting `routes:` renders no Routes, and there is no `enabled:` flag to set. Before using them, satisfy the platform prerequisite above: the Gateway API CRDs for the kinds you picked (the `v1alpha2` kinds need the experimental/alpha channel), a `GatewayClass`, and a `Gateway` whose listeners match the `parentRefs[].sectionName` you reference (in [`examples/gateway-api/`](examples/gateway-api/) the routes point at pre-existing Gateways in the `gateway-system` namespace — the example is render-only and creates none of them). At render time every route must carry a non-empty `parentRefs` list whose entries name a Gateway (`name` required), plus exactly one traffic definition — native `rules:` (non-empty, each with `backendRefs`) **xor** the `port:` shorthand (`backend:` is allowed only with the shorthand); unknown route fields or route kinds, and kind-inappropriate fields such as `hostnames:` on TCP/UDP routes, fail rendering. Backend shorthand `service.ref` must resolve to a chart-managed Service of this release, while `service.name` is a literal name requiring a numeric port (`ref` and `name` together fail). What rendering cannot check is that the named Gateway actually exists in the cluster: a route pointing at a missing Gateway renders but will not be `Accepted` — check its status conditions during diagnosis (§13). Full contract: [`docs/values.md`](docs/values.md) “Traffic”; inventory: [`docs/resources.md`](docs/resources.md) §2.

```yaml
apps:
  api:
    routes:
      http:
        public:
          parentRefs:
            - {name: public, namespace: gateway-system, sectionName: https}
          hostnames: [api.example.com]
          port: http
      grpc:
        internal: {parentRefs: [{name: internal, namespace: gateway-system}], port: grpc}
```

## 8. Autoscaling, availability & policy

One autoscaling object per app — `HPA` (autoscaling/v2) or `KEDA ScaledObject`; both on one workload is rejected. `disruptionBudget:` (policy/v1 PDB; exactly one of `minAvailable`/`maxUnavailable`). Monitoring: `ServiceMonitor`, `PodMonitor`, `PrometheusRule` + shorthand `monitoring.metrics.port`. Policies: native `networkPolicies:` per app, `networkPolicy.defaultDeny: true` shorthand, app-aware `fromApp`/`toApp` selectors, Cilium `CiliumNetworkPolicy` / `CiliumClusterwideNetworkPolicy`.

RBAC, ServiceAccounts, cert-manager Certificates/Issuers, Argo CD Applications/ApplicationSets are supported natively; everything else flows through `extraObjects` (Flux, ExternalDNS, OTel Operator, Istio, Crossplane, Kyverno, Strimzi, CloudNativePG, VictoriaMetrics, custom CRDs…).

## 9. Mutation API

```yaml
apps:
  api:
    overrides:                    # deep-merged into the generated object
      metadata: {}
      workload: {}
      pod: {}

patches:                          # release level, after rendering
  - target: {kind: Deployment, app: api}
    type: merge                   # or json6902
    patch:
      spec:
        template:
          metadata:
            annotations: {example.com/foo: bar}

extraObjects: []                  # raw manifests, root and app level
```

Patches apply in list order, last stage of all (later patches win; `merge` replaces lists). A `merge` body must be a map and a `json6902` body a non-empty op list; `json6902` array-element ops are unsupported (replace the whole list via `merge`), and `remove`/`copy`/`move` against a missing key fail rendering rather than silently succeeding — see [`docs/values.md`](docs/values.md) “Merge precedence”.

ConfigMap changes optionally roll workloads (`checksum/config` annotation).

## 10. Compose frontend

Isolated under `compose:` — normalized into the same internal model and rendered by the same engine. Supports images, command/entrypoint, environment, ports (`"8080:8080"`), expose, volumes/named volumes, configs, secrets (existing-Secret refs), healthcheck→probes, deploy.replicas/resources, and chart extensions via `x-kubernetes:`. Unsupported semantics (`depends_on`, `links`, `build`, `profiles`, …) fail validation loudly instead of being silently ignored.

## 11. Reference conventions

| Key | Meaning | Example |
|---|---|---|
| `ref` | Logical resource managed by this chart/release | `persistentVolumeClaim.ref: data` → `apps.<app>.persistentVolumeClaims.data` (falls back to root `persistentVolumeClaims.data`) |
| `name` | Literal existing Kubernetes resource name | `persistentVolumeClaim.name: externally-created-pvc` |

Applies uniformly to ConfigMaps, Secrets, PVCs, Services, ServiceAccounts, certificates and monitoring targets.

## 12. Security

- Defaults: `allowPrivilegeEscalation: false` + `capabilities.drop: [ALL]` (overridable globally/per-app/per-container); not forced onto `readOnlyRootFilesystem`/`runAsNonRoot` since some images legitimately need exceptions.
- No plaintext Secret generation; unsafe native-Secret opt-in is intentionally absent.
- Cluster-scoped kinds (`ClusterRole`, `ClusterRoleBinding`, `ClusterSecretStore`, `ClusterIssuer`, `CiliumClusterwideNetworkPolicy`, …) require `global.allowClusterScopedResources: true` and otherwise fail rendering.

## 13. Installation & usage

Requires Helm ≥ 3.8 on the client and the cluster prerequisites above. Always use the same chart source, the same pinned version (for OCI), and the same values file(s) for render, install, and upgrade — most "works on my machine" failures are a version or values drift between those steps. From a checkout (`.` is the chart; substitute an extracted package directory if you unpacked one):

```console
# Render and inspect before touching the cluster
helm lint . -f values.yaml
helm template my-release . -f values.yaml --namespace apps > render.yaml
# review render.yaml, then install
helm install my-release . -f values.yaml --namespace apps --create-namespace
```

For a released OCI version, pin it in every command (see the quickstart): `helm template|install|upgrade … oci://ghcr.io/tldr-devops/charts/universal-app --version <pinned-version>`. `helm pull oci://ghcr.io/tldr-devops/charts/universal-app --version <pinned-version>` downloads exactly that package if you want to inspect or mirror it first.

**Update.** Record the values file(s) you installed with. An upgrade re-renders from the source you pass now:

```console
helm upgrade my-release oci://ghcr.io/tldr-devops/charts/universal-app \
  --version <new-pinned-version> -f values.yaml --namespace apps
helm status my-release --namespace apps
```

`helm upgrade --install` performs install-or-upgrade in one command. If values were supplied ad hoc at install time (`--set`, extra `-f` files you no longer pass), pass `--reset-values` on upgrade to rebuild values from the chart defaults plus the flags you supply now — and re-supply everything you intend to keep, because nothing is carried over. `--reuse-values` does the opposite (starts from the last release's values). Choose deliberately; do not rely on remembering which mode a previous command used. Because lists replace (§2), an upgrade values file that redefines a list must contain the complete intended list.

**Rollback.** Helm keeps release revisions; rolling back restores the previous revision's chart and values:

```console
helm history my-release --namespace apps          # pick a revision number
helm rollback my-release <revision> --namespace apps
helm status my-release --namespace apps
```

A rollback returns the *manifests* to that revision; it does not undo data written to PVCs, and it does not remove platform objects the chart never owned (Gateways, CRDs, operators, pre-existing TLS Secrets). For a failed first install with no good revision, `helm uninstall my-release --namespace apps` removes the release's objects instead.

**Diagnosis.** Work from the render outward, with the same release name, namespace, chart version, and values file(s) as the failing command:

1. *Does it render?* `helm lint … -f values.yaml` and `helm template … -f values.yaml --namespace apps`. Chart validation failures abort with a `universal-app: …` message naming the offending key; strict levels of [`values.schema.json`](values.schema.json) (top level and `global`) reject typos — check, e.g., that keys live under `global:` when you meant them globally, and that cluster-scoped kinds have the §12 opt-in.
2. *What does the cluster have?* `helm status my-release -n apps`, `helm history my-release -n apps`, `helm get manifest my-release -n apps`, and `helm get values my-release -n apps -a` show the deployed revision and the values it was built from.
3. *Are workloads ready?* `kubectl get pods,deployments,statefulsets,jobs -n apps`, then `kubectl describe …` / `kubectl logs …` on the failing object and `kubectl get events -n apps --sort-by=.lastTimestamp`. Image-pull errors point back at the `image:`/pull-secret values; crash loops at the container `command`/`args`/`env`.
4. *Is traffic programmed?* The chart rendering a `Service`/Route is not proof the platform accepted it. Inspect `kubectl get httproute,grpcroute,tcproute,udproute,tlsroute -n apps` and `kubectl describe` the object for status conditions (`Accepted`/`Programmed`, parentRefs/hostnames/backendRefs). A missing Gateway listener or Gateway API CRD (§7) shows up here, not in `helm template`.
5. *Operator-backed objects pending?* For ExternalSecret/SealedSecret/Certificate/KEDA/PrometheusRule/Cilium/Argo CD objects, confirm the CRD and operator from the prerequisite table are installed, then read the object's status and the operator's own logs — the chart only renders the custom resource.

Worked examples live in [`examples/`](examples/) — every subdirectory is exercised by `./tests/run-tests.sh` (§14): positive examples (for example `minimal`, `web-app`, `multi-container`, `stateful`, `job`, `cronjob`, `deployment`, `daemonset`, `statefulset`, `compose-runnable`, `gateway-api`, `gateway-route-backends`, `gateway-route-patch`, `grpc-route-parent-port`, `http-route`, `persistent-storage`, `external-secrets`, `sealed-secrets`, `monitoring`, `autoscaling`, `network-policy`, `compose`, `compose-routes`, `full-stack`, `integrations`, `patches`, `rbac`, `references`, `storage-refs`, `workloads`) render and assert their output, while the `bad-*`, `route-*`, and other negative examples pin the exact `renderFailureMessage` they must fail with. The full-stack example renders but is **not installable as-is** — see §17.

The public API is the values surface + `values.schema.json`, versioned semantically: PATCH = fixes, MINOR = additive keys/features, MAJOR = breaking changes. Deprecated fields survive at least one minor where practical. Pin the chart version you tested — never float on "latest" for upgrades.

## 14. Development & testing

The gate needs Helm, `bash`, and `python3` with PyYAML (imported by `tests/checks.py`):

```console
./tests/run-tests.sh          # helm lint + helm template + assertions over all examples
./tests/run-tests.sh minimal  # subset by example name
```

For each `examples/<name>/values.yaml` the harness runs `helm lint` and `helm template`, then asserts the rendered documents against `examples/<name>/checks.yaml`; examples with a `renderFailureMessage` must fail rendering with exactly that message. On every push and pull request, CI runs that offline chart quality gate plus a separate `api-dry-run` job using an ephemeral kind cluster inside job-local DinD. The API job resolves the latest stable CRDs from the official Gateway API experimental, cert-manager, External Secrets, Sealed Secrets, KEDA, Prometheus Operator, Cilium, and Argo CD repositories; it logs source versions and digests, installs CRDs and fixture namespaces only, then applies every positive fixture with strict server-side dry-run. It starts no integration controllers or conversion webhooks and persists no rendered workloads or Services. This checks Kubernetes API admission against the selected kind version and current CRDs, not controller behavior, target-cluster compatibility, or application traffic. A fixture requiring a conversion webhook outside its storage version fails closed. There is still no `kubeconform`/offline schema-catalog step in `.github/workflows/ci.yml`, `.github/workflows/release.yml`, or `tests/run-tests.sh`; see [`docs/resources.md`](docs/resources.md) §10 for exact source repositories and limitations. The strict Gateway-route template validation described in §7 remains covered by the `route-*` negative examples and `gateway-route-*` positive examples.

## 15. Release process

1. Bump `version:` in `Chart.yaml` (semver without `v`; the tag must match it).
2. Merge to the default branch, then tag and push:

   ```console
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

3. `.github/workflows/release.yml` re-runs the full test suite, packages the chart (`helm package`), verifies the tag/version consistency, pushes `oci://ghcr.io/tldr-devops/charts/universal-app:X.Y.Z` to GHCR (the workflow derives the owner from the repository owner, currently `tldr-devops`) and creates a GitHub Release with the packaged `.tgz`. The workflow splits into a read-only `prepare` job (test + package; it gates on `Chart.yaml version:` matching the pushed `vX.Y.Z` tag) and a separate `publish` job (`needs: prepare`) that verifies the prepared digest, runs an OCI preflight, pushes to GHCR, and creates the GitHub Release with the `.tgz`.

Consumers then install that exact version with `--version X.Y.Z` (§13); there is no floating tag to rely on.

The first release of a package is private by default — switch visibility in *Package settings* once if you want anonymous pulls.

## 16. Documentation map

| Document | Contents |
|---|---|
| [`docs/resources.md`](docs/resources.md) | Full inventory of Kubernetes built-in APIs and CRDs the chart can render, with exact `apiVersion`s, plus the validation tooling actually in the gate |
| [`docs/values.md`](docs/values.md) | Values reference: merge precedence, list replacement, per-section keys, Gateway route opt-in |

## 17. Example catalog

Worked examples live in [`examples/`](examples/); each subdirectory is exercised by `./tests/run-tests.sh` (§14) — positive examples render and assert their rendered documents against `examples/<name>/checks.yaml`, while `bad-*`, `route-*` and other negative examples pin the exact `renderFailureMessage` they must fail with. Each example below links directly to its `values.yaml`, the only file you need to copy and adapt.

| Example | What it shows | Installable? | Prerequisites beyond a cluster ≥1.25 that can pull the images |
|---|---|---|---|
| [`deployment/values.yaml`](examples/deployment/values.yaml) | Base Deployment: single nginx web app with its automatic Service, readiness/liveness probes and resource limits (§18.2) | Yes | None |
| [`daemonset/values.yaml`](examples/daemonset/values.yaml) | Per-node DaemonSet (Fluent Bit) with a chart-managed ConfigMap mounted into the container | Yes | None |
| [`statefulset/values.yaml`](examples/statefulset/values.yaml) | Single-node StatefulSet (PostgreSQL): chart-created PVC mount plus an environment variable sourced from a pre-existing Secret by literal name (§18.7) | Yes | Pre-create Secret `pg-credentials` (key `password`) in the release namespace; a default StorageClass for the PVC |
| [`compose-runnable/values.yaml`](examples/compose-runnable/values.yaml) | Compose frontend: nginx + redis Deployments and a one-shot busybox Job; named Compose volumes become chart-created PVCs | Yes | A default StorageClass for the two implicit PVCs |
| [`full-stack/values.yaml`](examples/full-stack/values.yaml) | Extended render scenario: Deployment `api` (HTTPRoute, PVC, chart-managed ExternalSecret, HPA, PDB, ServiceMonitor, NetworkPolicy, ServiceAccount), Deployment `frontend` (the NetworkPolicy's `fromApp` ingress peer), and a CronJob referencing a pre-existing Secret (§18.5) | **No — not as-is** | Replace the placeholder `example/api:1.4` image with a real image listening on 8080/9090; pre-create Secret `existing-db-creds` (key `password`) in the release namespace; provide Gateway `public` in `gateway-system`; install the External Secrets operator with a **pre-existing** ClusterSecretStore `production` (not rendered by this example; it must carry its own AWS Secrets Manager auth for `eu-central-1` and hold key `production/database`, property `password`); provide StorageClass `standard`; run the Prometheus operator for the ServiceMonitor |

The remaining positive examples (`minimal`, `web-app`, `multi-container`, `stateful`, `job`, `cronjob`, `gateway-api`, `gateway-route-backends`, `gateway-route-patch`, `grpc-route-parent-port`, `http-route`, `persistent-storage`, `external-secrets`, `sealed-secrets`, `monitoring`, `autoscaling`, `network-policy`, `compose`, `compose-routes`, `integrations`, `patches`, `rbac`, `references`, `storage-refs`, `workloads`) are render fixtures: they pass the same gate, but with one exception they are not install targets as-is — `minimal` is installable as-is (public `nginx:1.27` image, no prerequisites), while several others use placeholder `ghcr.io/example/*` images that do not exist publicly, and several reference operators or Gateways the chart does not provide.

## 18. Deployment walkthrough: values to running workloads

This section walks through installing a Deployment stack end to end — rendering first, then installing — and then adding three common optional pieces: a CronJob, a Gateway route, and references to pre-existing Secret/PVC resources. Values snippets link to the runnable examples in §17.

### 18.1 Exact prerequisites

Use the same release name, namespace, chart version and values file(s) for render, install and upgrade (§13). The chart-vs-platform prerequisite table in **Prerequisites: chart vs platform** lists every client- and platform-side requirement; this table restates only the ones this walkthrough touches, per feature.

| Feature you enable | Platform prerequisite | If it is missing |
|---|---|---|
| Any workload | Kubernetes ≥1.25.0-0, a target namespace, RBAC to create/update the kinds you enable | Install/Apply errors; Helm still renders |
| PVCs from `mounts.pvc.size` / `persistentVolumeClaims` | A default StorageClass, or the `storageClass` you name | PVCs stay `Pending` |
| Gateway routes (`apps.*.routes.*`) | Gateway API CRDs for every kind you use (`v1alpha2` kinds need the experimental/alpha channel), a `GatewayClass`, and a `Gateway` whose listeners match your `parentRefs`; the chart creates none of these (§7) | Routes render but are not `Accepted`, or the API server rejects them if the CRDs are absent |
| ExternalSecret / SecretStore | External Secrets operator + CRDs, plus a store that already exists under the exact literal `secretStoreRef` name/kind — e.g. the pre-existing `ClusterSecretStore` `production` the full-stack example references (this chart renders none for that ref; that store must carry its own provider auth, e.g. AWS Secrets Manager in `eu-central-1` holding the referenced key). To have the chart render a store instead, add `secretStores:` (namespaced) or `clusterSecretStores:` (cluster-scoped; additionally needs `global.allowClusterScopedResources: true`, §12): it is named `<release>-<key>`, and `secretStoreRef` is passed through literally, so set the ref's name to that rendered name for your release. | Objects render but nothing reconciles them, or the ExternalSecret stays not-ready |
| ServiceMonitor / PodMonitor / PrometheusRule | Prometheus operator + CRDs | Objects render but are never scraped or processed |

Images: every `image:` must be pullable by the cluster; attach pull secrets (`global.imagePullSecrets` or app-level) for private images (§4).

### 18.2 Step 1 — write the values file

Start from [`examples/deployment/values.yaml`](examples/deployment/values.yaml), which is installable as-is. There is deliberately no copy of its YAML here — that file is the walkthrough's values, so copy it and adapt it: as checked in it defines exactly one app, `apps.web`, with:

- `replicas: 2`, image `nginx:1.27`, deterministic Deployment name `<release>-web` (default type, §3);
- port `http` with `containerPort: 80` and `servicePort: 80` (nginx really listens on 80), which generates the automatic Service `<release>-web` exposing that port (§5);
- readiness and liveness probes: `httpGet /` on the named `http` port;
- resource requests (`cpu: 50m`, `memory: 64Mi`) and a memory limit (`128Mi`);
- no `enabled:` flags — presence of the key enables the resource (§2).

### 18.3 Step 2 — render before you install

Never install without rendering first, with the exact release name, namespace, chart version and values file(s). The commands below use the walkthrough's values file by its exact path from the chart/repo root — `-f values.yaml` would instead pick up the chart's own defaults (which render no workloads):

```console
helm lint . -f examples/deployment/values.yaml
helm template my-release . -f examples/deployment/values.yaml --namespace apps > render.yaml
```

Review `render.yaml`, then install:

```console
helm install my-release . -f examples/deployment/values.yaml --namespace apps --create-namespace
```

For a released OCI chart, substitute `oci://ghcr.io/tldr-devops/charts/universal-app --version <pinned-version>` for `.` and pin the same version in every command (§13).

### 18.4 Step 3 — verify

```console
helm status my-release --namespace apps
kubectl get pods,deployments,services -n apps
kubectl logs deploy/my-release-web -n apps
```

If something is wrong, diagnose from the render outward with the same release name, namespace, chart version and values as the failing command (§13).

### 18.5 Optional: add a CronJob (full-stack pattern)

The full-stack example's `cleanup` app shows a schedule-driven Job:

```yaml
apps:
  cleanup:
    type: CronJob
    schedule: "0 3 * * *"
    concurrencyPolicy: Forbid
    successfulJobsHistoryLimit: 3
    failedJobsHistoryLimit: 1
    image: docker.io/library/busybox:1.36   # fully-qualified: global.imageRegistry would otherwise prefix short names
    command: [echo, cleanup]
    env:
      DATABASE_PASSWORD:
        secret:
          name: existing-db-creds   # literal pre-existing Secret, never generated
          key: password
```

Prerequisites: the referenced Secret must already exist in the release namespace (`kubectl create secret generic existing-db-creds --from-literal=password=<pw> -n apps`); `timeZone` needs Kubernetes ≥1.27; the image must be pullable. `timeZone`, `startingDeadlineSeconds`, `suspend`, history limits and concurrency policy are optional (§3).

Do not install `examples/full-stack/values.yaml` as-is: its `api` image (`example/api:1.4`) is a placeholder that does not exist publicly, its route references a Gateway (`public` in `gateway-system`) the chart never creates, and its database ExternalSecret references a pre-existing `ClusterSecretStore` named `production` (with its own AWS Secrets Manager auth) that this example deliberately does not render (§18.1). Use it as a shape reference (§17), substituting a real image and providing every platform prerequisite in §18.1.

### 18.6 Optional: add a Gateway route (HTTPRoute)

```yaml
apps:
  api:
    routes:
      http:
        public:
          parentRefs:
            - {name: public, namespace: gateway-system, sectionName: https}
          hostnames: [api.example.com]
          port: http
```

Exact prerequisites (the chart creates none of these):

- Gateway API CRDs for every kind you use (`gateway.networking.k8s.io/v1` for HTTPRoute/GRPCRoute; `v1alpha2` kinds need the experimental/alpha channel) plus a Gateway controller programmed against them;
- a `GatewayClass` and a `Gateway` named `public` in `gateway-system` with a listener whose `name` matches `parentRefs[].sectionName` (`https` here).

`parentRefs` is required and non-empty on every route; omitting it fails rendering. Rendering cannot prove the named Gateway exists — after install, confirm with `kubectl describe httproute -n apps` that the route's `Accepted`/`Programmed` conditions are true; a route pointing at a missing Gateway renders but is never accepted (§7). Cross-namespace parents/backends are subject to your controller's policy — check the Route's status and reasons rather than assuming acceptance.

### 18.7 Optional: reference an existing Secret or PVC

**Existing Secret (literal name, never generated):**

```yaml
env:
  DATABASE_PASSWORD:
    secret:
      name: existing-db-creds   # literal existing Kubernetes Secret name
      key: password
```

Prerequisite: `kubectl create secret generic existing-db-creds --from-literal=password=<pw> -n apps` before installing. The chart references it via `secretKeyRef` and never generates a plaintext Secret value (§6, §12). `ref` instead of `name` would resolve a chart-managed `apps.*.secrets.<key>` — chart-managed secrets group logical outcomes backed by operators (ExternalSecrets, SealedSecrets), not plaintext generation.

**Existing PVC (literal name, no claim created):**

```yaml
mounts:
  data:
    path: /data
    pvc:
      name: externally-created-pvc   # literal existing PVC; chart creates no claim
```

Prerequisite: the PVC must already exist in the release namespace. Creation shorthand (`pvc: {size: 10Gi, accessMode: ReadWriteOnce}` without `ref`/`name`) creates a chart-managed claim instead (§6); `ref` resolves `apps.<app>.persistentVolumeClaims.<key>` (falling back to root `persistentVolumeClaims.<key>`); `name` is a literal existing name (§11 reference conventions).
