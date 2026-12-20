# Values Reference

Public API of the chart. Presence of a dictionary key enables a resource; absence disables it.

See the [generated schema inventory](values-schema-reference.md) for a nested table of paths, types, defaults, and descriptions. This inventory supplements this authoritative guide; it does not replace the merge semantics or usage guidance below.

Validated by Helm against [`values.schema.json`](../values.schema.json) whenever you run `helm lint`, `helm template`, `helm install`, or `helm upgrade` with this chart: top-level keys and `global` are strict (`additionalProperties: false`, so typos fail fast); app-level and operator-native structures stay open-ended. This file is the human-readable summary — when in doubt, the rendered output (`helm template`) is authoritative.

## Merge precedence and list replacement

Merging happens in two layers. Confusing them is the most common source of "my overlay file broke production" surprises, especially for lists.

### Layer 1 — Helm coalesces your values sources

Chart defaults from [`values.yaml`](../values.yaml) are overridden by each `-f` file in the order you pass them, then by `--set` flags. For every key:

- **maps deep-merge** recursively, key by key;
- **scalars replace**;
- **lists replace entirely** — never appended, never merged by index.

So an overlay file that sets `global.tolerations`, an app's `command`/`args`/`envFrom`, `imagePullSecrets`, `extraObjects`, or `patches` must repeat the *complete* intended list. If you only pass the delta, the earlier entries are gone — by design, not by accident. (Map-typed APIs such as `env:` avoid this: override one key, keep the rest.)

```yaml
global:
  env: {LOG_LEVEL: info, TZ: UTC}
  tolerations:
    - {key: dedicated, value: api, effect: NoSchedule}
```

```yaml
# overlay.yaml — env merges per-key; the tolerations list REPLACES base.yaml's
apps:
  api:
    env: {LOG_LEVEL: debug}          # TZ: UTC survives
    tolerations:
      - {key: dedicated, value: api, effect: NoSchedule}
      - {key: spot, value: "true", effect: PreferNoSchedule}
```

### Environment overlays (progressive same-app overlays)

A common pattern is to maintain a single base configuration and layer environment-specific overlays (dev, staging, prod). The chart's merge semantics ensure **stable resource identities** (names, selectors) across all environments while allowing per-environment customization.

```yaml
# values-base.yaml — common configuration for all environments
global:
  labels:
    app.kubernetes.io/part-of: platform
apps:
  web:
    type: Deployment
    replicas: 3
    image: ghcr.io/example/web:1.0.0
    ports:
      http: {containerPort: 8080, servicePort: 80}
    env:
      LOG_LEVEL: info
      APP_MODE: production
    configs:
      app-config:
        data:
          config.yaml: |
            server: {listen: ":8080"}
    routes:
      http:
        public:
          parentRefs: [{name: public-gateway, namespace: gateway-system, sectionName: https}]
          hostnames: [web.example.com]
          port: http
```

```yaml
# values-dev.yaml — development overlay
global:
  labels:
    environment: development
apps:
  web:
    replicas: 1
    image: ghcr.io/example/web:dev-latest
    env:
      LOG_LEVEL: debug
      APP_MODE: development
      DEBUG: "true"
    disruptionBudget: null          # disable PDB in dev
    networkPolicy:
      defaultDeny: false            # open for debugging
    routes:
      http:
        public:
          hostnames: [web.dev.example.com]  # list REPLACES base
```

```yaml
# values-staging.yaml — staging overlay
global:
  labels:
    environment: staging
apps:
  web:
    replicas: 2
    image: ghcr.io/example/web:staging-1.0.0
    routes:
      http:
        public:
          parentRefs: [{name: staging-gateway, namespace: gateway-system, sectionName: https}]
          hostnames: [web.staging.example.com]
```

```yaml
# values-prod.yaml — production overlay
global:
  labels:
    environment: production
apps:
  web:
    replicas: 5
    autoscaling:
      type: HPA
      minReplicas: 5
      maxReplicas: 20
      metrics:
        - type: Resource
          resource: {name: cpu, target: {type: Utilization, averageUtilization: 70}}
    routes:
      http:
        public:
          parentRefs: [{name: production-gateway, namespace: gateway-system, sectionName: https}]
          hostnames: [web.example.com, www.example.com]  # list REPLACES base (2 entries)
```

**Key merge behaviors demonstrated:**

| Behavior | Example |
|----------|---------|
| **Stable names** | `Deployment/demo-web`, `Service/demo-web`, `HTTPRoute/demo-web-public` identical across all overlays |
| **Stable selectors** | `app.kubernetes.io/name=web`, `app.kubernetes.io/instance=<release>` never change |
| **Map deep-merge** | `env:` — base has 3 keys, dev adds `DEBUG` (4 total), staging/prod override values but keep keys |
| **List replacement** | `hostnames:` — base has 1, dev/staging replace with 1, prod replaces with 2 |
| **Resource enable/disable** | `disruptionBudget: null` in dev removes PDB; present in base/staging/prod |
| **Field override** | `replicas`, `image`, `parentRefs.name` change per environment |

**Usage:**
```bash
# Development
helm template demo . -f examples/same-app-overlays/values-base.yaml -f examples/same-app-overlays/values-dev.yaml

# Staging
helm template demo . -f examples/same-app-overlays/values-base.yaml -f examples/same-app-overlays/values-staging.yaml

# Production
helm template demo . -f examples/same-app-overlays/values-base.yaml -f examples/same-app-overlays/values-prod.yaml
```

See [`examples/same-app-overlays/`](../examples/same-app-overlays/) for a complete working example with assertions.

Keep a stable app key across overlays; supply complete list values deliberately. Overlays configure values but do not create isolated environments or establish target-cluster compatibility. See [production readiness and deployment practices](production.md) for a readiness checklist.

### Dependency boundaries

- **Chart packaging:** this chart declares no Helm chart dependencies; normal use does not require `helm dependency update`.
- **Rendered APIs:** Kubernetes must serve the API versions and fields your selected values render. The chart's `kubeVersion` is a chart constraint, not a check of target-cluster API availability.
- **Optional platform resources:** Gateway API, External Secrets, cert-manager, KEDA, monitoring, Cilium, and Argo CD objects require their corresponding CRDs and, where reconciliation is needed, controllers installed separately. Cluster-scoped resources additionally need `global.allowClusterScopedResources: true` and appropriate cluster permissions. See [resource inventory and validation boundaries](resources.md).
- **Workload/runtime needs:** images, referenced Secrets, storage classes, metrics providers, routes, and policy enforcement depend on the target environment. A successful render does not check these prerequisites or application readiness.

### Layer 2 — the chart inherits `global` → app → container/resource

After Helm coalescing, templates build each object by inheriting in this order (later wins):
**chart defaults → `global` → `apps.<name>` → container/resource-specific → `overrides` → `patches`** (release-level, applied to the finished document last — see [patches](#patches)).

This layer is *per-field*, not one uniform deep-merge:

| Field | `global` → app/container behaviour |
|---|---|
| `env` | Map deep-merged per key; app/container wins per key. |
| `resources`, container `securityContext`, pod `securityContext`, `nodeSelector`, `labels`/`annotations` | Map deep-merged (`mergeOverwrite` in the helpers). Container security precedence is global → app `containerSecurityContext` → explicit container `securityContext`; app `securityContext` remains Pod-level. |
| `tolerations`, `topologySpreadConstraints`, `imagePullSecrets`, `affinity` | App value **replaces** the `global` value when set on the app (list-replace / whole-value semantics in `templates/_podspec.tpl`). |
| `envFrom` | Read at app/container level only in the current templates. `global.envFrom` exists in [`values.yaml`](../values.yaml) and the schema, but no helper consumes it today — do not rely on it reaching containers; set `envFrom` on the app/container (and remember it is a list: Layer-1 replacement applies). |
| `overrides.{metadata,workload,pod}` | Deep-merged into the generated object at the named location. |
| `patches` (`type: merge`) | JSON Merge Patch onto the finished document: maps merge, **lists replace**; later patches in the list win. The patch body must be a map. |
| `patches` (`type: json6902`) | Map targets only, body must be a non-empty op list; operations addressing array elements are rejected — replace the whole list with a `merge` patch. `remove` of a missing key and `copy`/`move` from a missing source fail rendering instead of silently succeeding. |

A consequence worth remembering on upgrade: dropping a key from a named map (e.g. removing `apps.<name>`) removes the resource it enabled, while *emptying* a list (`tolerations: []`) only empties that list. If a field behaves unexpectedly, render and compare — `helm template` output wins over any summary, including this one.

## global

| Key | Type | Default | Purpose |
|---|---|---|---|
| `nameOverride` / `fullnameOverride` | string | `""` | Replace the base prefix of every generated name (`<P>-<app>[-<resource>]`) |
| `namespace` | string | release ns | Target namespace for all generated resources |
| `labels`, `annotations` | map | `{}` | Added to every generated object (user labels win over standard) |
| `imageRegistry` | string | `""` | Prefix images lacking an explicit registry host |
| `imagePullSecrets` | list | `[]` | Pod-level pull secrets (`string` or `{name}` entries) |
| `storageClass` | string | `""` | Default for PVCs / volumeClaimTemplates (`"-"` disables) |
| `env` | map | `{}` | Deep-merged per key into every container; app/container value wins per key |
| `envFrom` | list | `[]` | Declared for symmetry with `env`, but **not consumed by the current templates** (see merge Layer 2 above) — set `envFrom` per app/container instead |
| `resources` | map | `{}` | Default container resources (deep-merged) |
| `securityContext` | map | `{}` | Pod-level securityContext defaults |
| `containerSecurityContext` | map | `{}` | Container security defaults (global → app → explicit container); does not apply to Pod securityContext |
| `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints` | | `{}`/`[]` | Scheduling defaults: `nodeSelector` deep-merges; `tolerations`, `topologySpreadConstraints`, and `affinity` are replaced wholesale by an app-level value when set (Layer 2) |
| `priorityClassName`, `runtimeClassName` | string | `""` | |
| `terminationGracePeriodSeconds` | number | 30 | |
| `allowClusterScopedResources` | bool | false | Gate for ClusterRole/Binding, ClusterSecretStore, ClusterIssuer, CiliumClusterwideNetworkPolicy |
| `crdApiVersions[group][kind]` | map of strings | built-in defaults | Override API version for chart-generated CRDs. Built-ins: Gateway API routes; ESO ExternalSecret/SecretStore/ClusterSecretStore; Bitnami SealedSecret; cert-manager Certificate/Issuer/ClusterIssuer; Cilium policies; KEDA ScaledObject; Prometheus ServiceMonitor/PodMonitor/PrometheusRule; Argo CD Application/ApplicationSet. Values are `version` only (for example `v1`), not `group/version`. The entire map is validated even when no corresponding resource is rendered. |
| `externalSecrets.apiVersion` | string | unset (registry-backed) | Legacy override shared by all three ESO kinds. When non-empty, it takes precedence over `crdApiVersions.external-secrets.io` for all ESO kinds. |

### CRD API versions

Helm's normal values merge applies to the registry: maps merge by key, while lists replace. For chart 1.1.0 on a Gateway API **v1.0.0** installation, pass this overlay after your base values file to select the older experimental route APIs (keep `HTTPRoute` at `v1`). The overlay selects versions; it does not install CRDs or a controller.

```yaml
global:
  crdApiVersions:
    gateway.networking.k8s.io:
      TCPRoute: v1alpha2
      UDPRoute: v1alpha2
      TLSRoute: v1alpha2
```

Use only versions actually served by your installed CRDs. `--reuse-values` preserves old release values, including prior overrides; inspect `helm get values` and explicitly remove or update stale `global.externalSecrets.apiVersion` / registry entries when changing versions, since the legacy ESO value wins while non-empty.

## apps.<name> — workload

`type`: `Deployment` (default) | `StatefulSet` | `DaemonSet` | `Job` | `CronJob` | `Pod`.

Common keys: `image` (string or `{repository,tag,digest,pullPolicy}`), `command`, `args`, `workingDir`, `ports`, `env`, `envFrom`, `mounts`, `resources`, `containerSecurityContext`, `probes.{liveness,readiness,startup}`, `lifecycle`, plus PodSpec fields directly on the app (`serviceAccountName`, `automountServiceAccountToken`, `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints`, `priorityClassName`, `runtimeClassName`, `schedulerName`, `terminationGracePeriodSeconds`, `dnsPolicy`, `dnsConfig`, `hostAliases`, `hostNetwork/hostPID/hostIPC`, `enableServiceLinks`, `restartPolicy`, `securityContext` = pod-level). Set per-container overrides at `containers.<name>.securityContext`.

Kind-specific: `replicas`, `strategy`, `minReadySeconds`, `revisionHistoryLimit`, `progressDeadlineSeconds` (Deployment); `serviceName`, `podManagementPolicy`, `updateStrategy`, `volumeClaimTemplates` (StatefulSet); `updateStrategy` (DaemonSet); `backoffLimit`, `completions`, `parallelism`, `ttlSecondsAfterFinished`, `activeDeadlineSeconds`, `completionMode`, `suspend`, `manualSelector` (Job/CronJob job spec); `schedule`, `timeZone`, `concurrencyPolicy`, `startingDeadlineSeconds`, `successfulJobsHistoryLimit`, `failedJobsHistoryLimit` (CronJob); `restartPolicy` (Pod/Job).

Jobs omit `spec.selector` by default (the Job controller generates a unique selector); set `manualSelector: true` on a Job to emit the stable chart selector together with `manualSelector: true`. PVC shorthand (`persistentVolumeClaims`, mount `pvc.size`, `volumeClaimTemplates`, Compose named volumes) defaults `accessModes` to `[ReadWriteOnce]` when neither `accessMode`/`accessModes` nor `overrides.spec.accessModes` is set; an explicit mode is always preserved.

Mutually exclusive: implicit-container shorthand (`image`, `command`, `args`, `ports`, `env`, `envFrom`, `mounts`, `resources`, `probes`, `lifecycle`, `workingDir`) and explicit `containers:` map; supplying app-level shorthand together with `containers:` fails render-time validation. Use app-level shorthand for one container, or define the complete container configuration under `containers.<name>`. Global defaults still apply to explicit containers, and each container's values win (see [`examples/multi-container/`](../examples/multi-container/) for global `LOG_LEVEL=info` overridden by container `LOG_LEVEL=debug`). App-level container defaults cannot be combined with explicit `containers:`. App-level `mounts` bind to the implicit container only.

StatefulSet per-pod storage uses `volumeClaimTemplates.<key>` plus a mount with the same key and `volumeClaimTemplate: true`. This emits the StatefulSet claim template and a volumeMount named exactly `<key>`; it deliberately does not emit a pod `volumes` entry or a standalone PVC. The reference is validated at render time and is valid only on a StatefulSet. Example: `examples/statefulset-claims`.

Related sub-maps: `containers`, `initContainers`, `volumes`, `services`, `configs`, `secrets`, `persistentVolumeClaims`, `routes.{http,grpc,tcp,udp,tls}`, `autoscaling`, `monitoring`, `disruptionBudget`, `networkPolicy` (+ `networkPolicies`), `serviceAccount`, `extraObjects`, `overrides.{metadata,workload,pod}`, `annotations`, `podAnnotations`.

## Reference conventions

- `ref` — chart-managed logical resource (resolved to `<P>-<app>-<key>` or `<P>-<key>`)
- `name` — literal existing Kubernetes name

## Gateway API `routes` (opt-in)

Adding any key under `routes.{http,grpc,tcp,udp,tls}` renders exactly those Route kinds at the registry-selected version (default `gateway.networking.k8s.io/v1`) — see [`resources.md`](resources.md) §2 for the full inventory. There is no enable flag and, critically, **the chart never creates a `Gateway`, `GatewayClass`, or the Gateway API CRDs**. Opting in means your platform already provides:

1. CRDs serving the version selected in `global.crdApiVersions` for every kind you use (default `gateway.networking.k8s.io/v1`). TCPRoute, UDPRoute, and TLSRoute CRDs must still be included in the appropriate experimental bundle for the chosen Gateway API release; served GVK version and CRD installation channel are distinct. Controller implementation support is external;
2. a `GatewayClass` and a `Gateway` object, with listeners whose names match the `parentRefs[].sectionName` values you reference.

Set `parentRefs` explicitly on every route: it is **required and non-empty**, each entry needs a literal `name` (plus `namespace`/`sectionName`/`kind`/`group`/`port` as your Gateway layout requires), and omitting it — including for same-namespace default attachment — fails rendering. Rendering still cannot prove the named Gateway exists in the cluster (Helm has no cluster to ask): confirm in the cluster (`kubectl describe httproute …`, status `Accepted` conditions) that the parent Gateway and listeners exist and the route was programmed; a route pointing at a missing Gateway renders but is never accepted. Cross-namespace parents/backends are whatever your controller's policy allows — check its status/reason output rather than assuming.

Render-time contract (fails with a `universal-app: …` message; pinned by the `route-*` examples in [`examples/`](../examples/)):

- exactly one traffic definition per route: native `rules:` **xor** the `port:` shorthand; `backend:` only with the shorthand;
- `rules:` must be a non-empty list and every rule needs a non-empty `backendRefs` (`matches`/`filters`-only rules do not render);
- unknown route fields, unknown `routes.*` kinds (e.g. a `htp:` typo), empty route groups, `hostnames:` on TCP/UDP routes, and other kind-inappropriate fields are rejected;
- shorthand backends: `service.ref` must resolve to a chart-managed Service of this release (`apps.<app>.services.*`, root `services.*`, or the app's automatic Service); `service.name` is a literal outside name and requires a numeric `port` (a named port cannot resolve against a literal); `ref` and `name` together are rejected. `weight: 0` is preserved.
- native `backendRefs` entries require `name`, allow only known fields, and validate `port` (1–65535) and `weight` (0–65535).
- `GRPCRoute` rules allow `matches`, `filters`, `backendRefs` only — `timeouts`/`sessionPersistence` are HTTP-only and rejected for `GRPCRoute`.

Two authoring modes per route (see [`examples/gateway-api/`](../examples/gateway-api/) for both):

- **Shorthand:** `port: <service-port-name>` (optionally `backend: {service: {ref}}`, defaulting to the app's default Service) builds one default rule whose `backendRefs[0]` names the resolved Service and numeric port. A named port that matches no port of the referenced Service fails rendering.
- **Native `rules:`:** `matches`, `filters`, `backendRefs` pass through with chart shorthand inside `backendRefs` (`{service: {ref|name}, port, weight}`) translated to native `backendRefs` the same way.

```yaml
apps:
  api:
    routes:
      http:
        public:
          parentRefs:
            - {name: public, namespace: gateway-system, sectionName: https}
          hostnames: [api.example.com]
          port: http            # shorthand -> default rule to the app Service
```

## patches

```yaml
patches:
  - target: {kind: Deployment, app: api, name: default}   # kind required; app/name optional filters
    type: merge        # JSON Merge Patch (lists replace!) | json6902
    patch: {...}       # merge: object | json6902: op list (add/remove/replace/copy/move/test, map targets)
```

Applied last to every matching generated document, in list order (later patches win; sequential `merge` patches replace lists rather than appending — pinned by [`examples/gateway-route-patch/`](../examples/gateway-route-patch/)). json6902 array-element operations are intentionally unsupported — replace whole lists via `merge`. A `merge` body must be a map and a `json6902` body a non-empty op list; `remove` of a missing key and `copy`/`move` from a missing source fail rendering.

## compose

Isolated frontend normalized into the same model: `services` (image, entrypoint/command, user, environment, ports, expose, volumes, configs, secrets, healthcheck, deploy.replicas/resources, restart), top-level `configs` (inline `content`) / `secrets` (external only) / `volumes`. Extensions via `x-kubernetes:` deep-merge last. Healthcheck `interval`/`timeout`/`start_period` accept integer seconds or a duration using `h`/`m`/`s` units (e.g. `30s`, `1m30s`) and are converted to integer probe seconds (`periodSeconds`/`timeoutSeconds`/`initialDelaySeconds`); fractional or sub-second values, unknown units, and values below 1s for `interval`/`timeout` (below 0s for `start_period`) fail rendering. Unsupported semantics (`depends_on`, `links`, `network_mode`, `ipc`, `pid`, `devices`, `build`, `extends`, `profiles`, `networks`) and bind mounts fail rendering.
