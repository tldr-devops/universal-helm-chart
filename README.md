# Universal Application Helm Chart

[![CI](https://github.com/example/universal-helm-chart/actions/workflows/ci.yml/badge.svg)](https://github.com/example/universal-helm-chart/actions/workflows/ci.yml)
[![Release](https://github.com/example/universal-helm-chart/actions/workflows/release.yml/badge.svg)](https://github.com/example/universal-helm-chart/actions/workflows/release.yml)

A single, dependency-free Helm chart for describing and deploying **arbitrary application stacks** on Kubernetes — from one small container to complex multi-component systems — without forking the chart.

- **Helm:** `>=3.8.0`
- **Kubernetes:** `>=1.25`
- **License:** Apache-2.0

```console
helm install my-release ./universal-app -f my-values.yaml
```

Install a released version from GitHub Container Registry (OCI):

```console
helm registry login ghcr.io            # a GitHub token with read:packages
helm install my-release oci://ghcr.io/<owner>/charts/universal-app \
  --version 1.2.3 -f my-values.yaml
```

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

A workload may contain: an implicit main container *or* explicit `containers:` (+ `initContainers:`), Services, Ingress/Gateway routes, configs, secrets, mounts/PVCs, autoscaling, monitoring, policies and app-local `extraObjects`.

Inheritance chain (later wins):

```text
hardcoded chart defaults → global → apps.<name> → container/resource-specific → overrides → patches
```

Merge semantics: maps deep-merge recursively; scalars replace; **lists replace** (no automatic list merging — prefer map-based APIs).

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

**Ingress** (first-class, native structures) and **Gateway API Routes**: `HTTPRoute`, `GRPCRoute` (`gateway.networking.k8s.io/v1`), `TCPRoute`, `UDPRoute`, `TLSRoute` (`gateway.networking.k8s.io/v1alpha2`). The chart creates no Gateways/GatewayClasses — Routes attach to existing Gateways via `parentRefs`. Shorthand infers the backend from `port:`; advanced mode keeps native `rules:`.

```yaml
apps:
  api:
    ingress:
      public:
        className: nginx
        hosts:
          - host: api.example.com
            paths:
              - path: /
                pathType: Prefix
                backend: {service: {ref: main}, port: http}
        tls: [{secretName: api-tls, hosts: [api.example.com]}]
    routes:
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

Requires Helm ≥ 3.8. Render locally, then install:

```console
helm template my-release ./universal-app -f values.yaml > render.yaml   # inspect
helm lint ./universal-app -f values.yaml
helm install my-release ./universal-app -f values.yaml --namespace apps --create-namespace
helm upgrade my-release ./universal-app -f values.yaml
```

Worked examples live in [`examples/`](examples/) (each renders successfully in CI): `minimal`, `web-app`, `multi-container`, `stateful`, `job`, `cronjob`, `gateway-api`, `ingress`, `persistent-storage`, `external-secrets`, `sealed-secrets`, `monitoring`, `autoscaling`, `network-policy`, `compose`, `full-stack`.

The public API is the values surface + `values.schema.json`, versioned semantically: PATCH = fixes, MINOR = additive keys/features, MAJOR = breaking changes. Deprecated fields survive at least one minor where practical.

## 14. Development & testing

```console
./tests/run-tests.sh          # helm lint + helm template + assertions over all examples
./tests/run-tests.sh minimal  # subset by example name
```

The same gate runs on every push and pull request (`.github/workflows/ci.yml`).

## 15. Release process

1. Bump `version:` in `Chart.yaml` (semver; the tag must match it).
2. Merge to the default branch, then tag and push:

   ```console
   git tag v1.2.3
   git push origin v1.2.3
   ```

3. `.github/workflows/release.yml` re-runs the full test suite, packages the chart (`helm package`), verifies the tag/version consistency, pushes `oci://ghcr.io/<owner>/charts/universal-app:1.2.3` to GHCR and creates a GitHub Release with the packaged `.tgz`.

The first release of a package is private by default — switch visibility in *Package settings* once if you want anonymous pulls.

## 16. Documentation map

| Document | Contents |
|---|---|
| [`docs/resources.md`](docs/resources.md) | Full inventory of Kubernetes built-in APIs and CRDs used by the chart, with exact `apiVersion`s |
| [`docs/values.md`](docs/values.md) | Values reference (grows with implementation phases) |
