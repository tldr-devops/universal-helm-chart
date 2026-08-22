# Values Reference

Public API of the chart. Merge order: **chart defaults → `global` → `apps.<name>` → resource-specific → `overrides` → `patches`**. Maps deep-merge recursively; scalars replace; **lists replace entirely**. Presence of a dictionary key enables a resource; absence disables it.

Validated at install time by [`values.schema.json`](../values.schema.json): top-level keys and `global` are strict (typos fail fast); app-level and operator-native structures stay open-ended.

## global

| Key | Type | Default | Purpose |
|---|---|---|---|
| `nameOverride` / `fullnameOverride` | string | `""` | Replace the base prefix of every generated name (`<P>-<app>[-<resource>]`) |
| `namespace` | string | release ns | Target namespace for all generated resources |
| `labels`, `annotations` | map | `{}` | Added to every generated object (user labels win over standard) |
| `imageRegistry` | string | `""` | Prefix images lacking an explicit registry host |
| `imagePullSecrets` | list | `[]` | Pod-level pull secrets (`string` or `{name}` entries) |
| `storageClass` | string | `""` | Default for PVCs / volumeClaimTemplates (`"-"` disables) |
| `env`, `envFrom` | map / list | `{}` / `[]` | Merged into every container (app/container level wins per key) |
| `resources` | map | `{}` | Default container resources (deep-merged) |
| `securityContext` | map | `{}` | Pod-level securityContext defaults |
| `containerSecurityContext` | map | hardened | Container securityContext defaults (`allowPrivilegeEscalation:false`, drop ALL) |
| `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints` | | `{}`/`[]` | Scheduling defaults (maps merge, lists replace) |
| `priorityClassName`, `runtimeClassName` | string | `""` | |
| `terminationGracePeriodSeconds` | number | 30 | |
| `allowClusterScopedResources` | bool | false | Gate for ClusterRole/Binding, ClusterSecretStore, ClusterIssuer, CiliumClusterwideNetworkPolicy |
| `externalSecrets.apiVersion` | string | `external-secrets.io/v1beta1` | ESO API group version override |

## apps.<name> — workload

`type`: `Deployment` (default) | `StatefulSet` | `DaemonSet` | `Job` | `CronJob` | `Pod`.

Common keys: `image` (string or `{repository,tag,digest,pullPolicy}`), `command`, `args`, `workingDir`, `ports`, `env`, `envFrom`, `mounts`, `resources`, `securityContext`, `probes.{liveness,readiness,startup}`, `lifecycle`, plus PodSpec fields directly on the app (`serviceAccountName`, `automountServiceAccountToken`, `nodeSelector`, `tolerations`, `affinity`, `topologySpreadConstraints`, `priorityClassName`, `runtimeClassName`, `schedulerName`, `terminationGracePeriodSeconds`, `dnsPolicy`, `dnsConfig`, `hostAliases`, `hostNetwork/hostPID/hostIPC`, `enableServiceLinks`, `restartPolicy`, `securityContext` = pod-level).

Kind-specific: `replicas`, `strategy`, `minReadySeconds`, `revisionHistoryLimit`, `progressDeadlineSeconds` (Deployment); `serviceName`, `podManagementPolicy`, `updateStrategy`, `volumeClaimTemplates` (StatefulSet); `updateStrategy` (DaemonSet); `backoffLimit`, `completions`, `parallelism`, `ttlSecondsAfterFinished`, `activeDeadlineSeconds`, `completionMode`, `suspend` (Job/CronJob job spec); `schedule`, `timeZone`, `concurrencyPolicy`, `startingDeadlineSeconds`, `successfulJobsHistoryLimit`, `failedJobsHistoryLimit` (CronJob); `restartPolicy` (Pod/Job).

Mutually exclusive: implicit-container shorthand (`image`, `command`, `args`, `ports`, `env`, `envFrom`, `mounts`, `resources`, `probes`, `lifecycle`, `workingDir`) and explicit `containers:` map. App-level `mounts` bind to the implicit container only.

Related sub-maps: `containers`, `initContainers`, `volumes`, `services`, `configs`, `secrets`, `persistentVolumeClaims`, `ingress`, `routes.{http,grpc,tcp,udp,tls}`, `autoscaling`, `monitoring`, `disruptionBudget`, `networkPolicy` (+ `networkPolicies`), `serviceAccount`, `extraObjects`, `overrides.{metadata,workload,pod}`, `annotations`, `podAnnotations`.

## Reference conventions

- `ref` — chart-managed logical resource (resolved to `<P>-<app>-<key>` or `<P>-<key>`)
- `name` — literal existing Kubernetes name

## patches

```yaml
patches:
  - target: {kind: Deployment, app: api, name: default}   # kind required; app/name optional filters
    type: merge        # JSON Merge Patch (lists replace!) | json6902
    patch: {...}       # merge: object | json6902: op list (add/remove/replace/copy/move/test, map targets)
```

Applied last to every matching generated document. json6902 array-element operations are intentionally unsupported — replace whole lists via `merge`.

## compose

Isolated frontend normalized into the same model: `services` (image, entrypoint/command, user, environment, ports, expose, volumes, configs, secrets, healthcheck, deploy.replicas/resources, restart), top-level `configs` (inline `content`) / `secrets` (external only) / `volumes`. Extensions via `x-kubernetes:` deep-merge last. Unsupported semantics (`depends_on`, `links`, `network_mode`, `ipc`, `pid`, `devices`, `build`, `extends`, `profiles`, `networks`) and bind mounts fail rendering.
