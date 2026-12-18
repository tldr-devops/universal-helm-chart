# Examples

Each positive example under `examples/` is a chart fixture discovered by `./tests/run-tests.sh`. A fixture normally contains `values.yaml` and `checks.yaml`; overlay fixtures use `values-base.yaml` plus `values-<environment>.yaml` and matching checks. The tests validate rendered output and assertions. They do not, by themselves, prove that a workload becomes Ready or that application traffic or an operator works.

Run the full chart gate or select fixtures by their stable IDs (paths relative to the repository root):

```console
./tests/run-tests.sh
./tests/run-tests.sh examples/minimal
./tests/run-tests.sh examples/production-deployment/dev
./tests/run-tests.sh tests/fixtures/negative/route-no-parent
```

## Scenarios

### Installable examples with public images

“Installable” here means the fixture uses public images and has no fixture-specific external image or credential dependency. Cluster resources, policies, storage, and application behavior may still need configuration; render success is not a runtime guarantee.

| Example | What it demonstrates | Prerequisites / limits |
|---|---|---|
| [`minimal/`](minimal/) | Minimal nginx Deployment | Kubernetes cluster able to pull `nginx:1.27`. |
| [`deployment/`](deployment/) | Deployment, automatic Service, probes, resource limits | Cluster able to pull the configured public nginx image. |
| [`web-app/`](web-app/) | Example API workload with configuration, Secret reference, PVC, probes, policy and HTTPRoute | Render-only fixture. Before use, provide the `external-db-creds` Secret and replace `ghcr.io/example/api:1.4` with an actual pullable application image; configure the referenced Gateway and storage as needed. Rendering does not verify application configuration or runtime behavior. |
| [`daemonset/`](daemonset/) | Baseline per-node Fluent Bit DaemonSet with a ConfigMap-mounted config | Uses dummy input and does not access or collect host logs; no special node labels, taints, host mounts, or namespace sharing are required. See the [usage notes](daemonset/README.md) for security boundaries and the optional [`scheduling overlay`](daemonset/values-scheduling.yaml), which requires nodes labeled `disktype=ssd`. |
| [`compose-runnable/`](compose-runnable/) | Compose-style nginx/Redis workloads and a Job | Requires storage provisioning for its PVCs. “Runnable” describes public fixture images, not verified application interaction or runtime readiness. |

### Workloads, storage, and configuration

| Example | What it demonstrates | Prerequisites / limits |
|---|---|---|
| [`statefulset/`](statefulset/) | StatefulSet with default headless Service, update policy, per-pod claim templates and PDB; includes a PgBouncer Deployment | Requires pullable images and provisioned StorageClasses (`fast` for WAL; default class for the other claim). `pg-credentials` Secret with `password` key must exist. Render assertions do not verify database replication or readiness. |
| [`statefulset-claims/`](statefulset-claims/) | Three-replica StatefulSet with a `volumeClaimTemplates` claim mounted per pod | Requires a provisioned default StorageClass; this fixture does not reference a Secret. Claim mounting is modeled in rendered resources, not exercised on a cluster. |
| [`persistent-storage/`](persistent-storage/) | PVC shorthand, StatefulSet claim templates and unified `mounts:` | Requires a provisioned default or explicitly selected StorageClass. |
| [`pvc-retention/`](pvc-retention/) | PVC `helm.sh/resource-policy: keep` annotation and chart-managed claim mount | Render-only: checks rendered YAML, not Helm uninstall or persistence behavior. The kept PVC is orphaned from Helm management; inventory it and arrange manual cleanup. Storage reclaim behavior is platform/provider controlled. |
| [`stateful/`](stateful/) | Three-replica PostgreSQL StatefulSet with headless Service, claim templates, disruption budget and PgBouncer | Render-only fixture. Runtime requires the `pg-credentials` Secret with `password`, provisioned default and `fast` StorageClasses, and pullable `postgres:16` and `edoburo/pgbouncer:1.23` images. Assertions do not verify readiness or database behavior. |
| [`storage-refs/`](storage-refs/) | Chart-managed `pvc.ref` versus literal `pvc.name` | Requires the named pre-existing PVC for the literal-name case. |
| [`multi-container/`](multi-container/) | Multiple containers sharing an `emptyDir` | Placeholder images; replace with pullable images before use. |
| [`precedence/`](precedence/) | Render-only checks of shorthand global → app → workload override → release patch precedence; explicit container-map default precedence is shown separately in [`multi-container/`](multi-container/) | App-level container shorthand cannot be combined with explicit `containers:`; this is intentionally rejected by validation. |
| [`job/`](job/) | One-shot Job options | Placeholder image; replace before installation. |
| [`cronjob/`](cronjob/) | CronJob scheduling, timezone, suspend and history options; Job-level fields under `jobTemplate` | Placeholder images. `timeZone` requires Kubernetes 1.27 or later. Rendering does not run the scheduled jobs. |
| [`worker/`](worker/) | Worker Deployment with KEDA autoscaling and ConfigMap-backed queue URL | Placeholder worker image; RabbitMQ endpoint and KEDA operator/CRDs required for useful runtime behavior. The ConfigMap URL is illustrative, not a credential. |
| [`configuration-recipes/`](configuration-recipes/) | ConfigMap, Secret reference, environment and mount configuration patterns | Any referenced Secret must exist in the target namespace. Render checks do not verify mounted application configuration. |
| [`networking-recipes/`](networking-recipes/) | Service, route and NetworkPolicy recipes | Gateway API CRDs and a matching pre-existing Gateway are needed for route acceptance; a NetworkPolicy-capable CNI is needed for policy enforcement. |

### Integrations and chart mechanics

| Example | What it demonstrates | Prerequisites / limits |
|---|---|---|
| [`gateway-api/`](gateway-api/) | HTTPRoute and GRPCRoute attachment | Gateway API CRDs for the rendered kinds, GatewayClass and matching Gateway/listeners. |
| [`http-route/`](http-route/) | HTTPRoute hostname and backend shorthand | Same Gateway API prerequisites. |
| [`grpc-route-parent-port/`](grpc-route-parent-port/) | GRPCRoute parent port matching | Same Gateway API prerequisites. |
| [`gateway-route-backends/`](gateway-route-backends/) | `service.ref` chart-managed backend versus literal `service.name` | Gateway API prerequisites; referenced chart Service must be defined. |
| [`gateway-route-patch/`](gateway-route-patch/) | Route patching and replacement behavior | Gateway API prerequisites. |
| [`compose-routes/`](compose-routes/) | Compose `x-kubernetes:routes` normalization | Gateway API prerequisites. |
| [`external-secrets/`](external-secrets/) | ExternalSecret backed by a ClusterSecretStore | External Secrets operator and CRDs; pre-existing ClusterSecretStore `production` configured for the target backend. |
| [`sealed-secrets/`](sealed-secrets/) | SealedSecret rendering | Sealed Secrets controller and CRD; encrypted data must be valid for the target controller/cluster. |
| [`monitoring/`](monitoring/) | ServiceMonitor, PrometheusRule and metrics port shorthand | Prometheus Operator and CRDs. |
| [`autoscaling/`](autoscaling/) | HPA metrics configuration | Metrics API/provider appropriate to the configured metrics. |
| [`network-policy/`](network-policy/) | NetworkPolicy and `fromApp`/`toApp` shorthand | NetworkPolicy-capable CNI for enforcement. |
| [`rbac/`](rbac/) | ServiceAccount, Role/RoleBinding and opt-in ClusterRole | ClusterRole requires `global.allowClusterScopedResources: true` and suitable permissions. |
| [`references/`](references/) | `ref` chart-managed resources versus literal `name` across resource types | Literal references must exist in the target namespace/cluster as appropriate. |
| [`patches/`](patches/) | Release-level merge and json6902 patches | No external prerequisite; patches must target rendered resources. |
| [`compose/`](compose/) | Compose frontend normalization | Render fixture only; not a Compose runtime. |
| [`integrations/`](integrations/) | cert-manager Certificate, KEDA, Cilium and Argo CD resource rendering | Corresponding operators/CRDs; cluster-scoped resources require explicit opt-in. |
| [`workloads/`](workloads/) | Deployment, StatefulSet, DaemonSet, Job, CronJob and Pod in one release | Image and storage requirements apply to the configured workloads. |

### Operational patterns (render examples, not production certification)

| Example | What it demonstrates | Prerequisites / limits |
|---|---|---|
| [`database-migration/`](database-migration/) | Serial migration Job configuration and operational caveats | Placeholder runner image; no database endpoint/credentials supplied. See its [usage notes](database-migration/README.md). It is not a working migration integration and Helm rollback does not reverse database changes. |
| [`high-availability/`](high-availability/) | Replicas, disruption budget, rollout settings, probes, topology spread and anti-affinity | Requires sufficient eligible nodes/capacity; strict zone spread can leave pods Pending. These controls do not guarantee uptime. |
| [`secure-workload/`](secure-workload/) | Hardened workload security settings | Image must support configured non-root/read-only filesystem settings; rendered security fields are not a security certification. |
| [`production-deployment/`](production-deployment/) | Base values plus dev/staging/prod overlays for workload, routing, scaling, monitoring and security settings | Placeholder application images; Gateway API and monitoring operators/CRDs for corresponding resources; selected storage classes and node labels must exist. Uses separate fixture IDs for `base`, `dev`, `staging`, and `prod`; not a certified production deployment. |
| [`blue-green/`](blue-green/) | Base and green-promotion HTTPRoute render cases with distinct blue/green backends | Render-only: checks configured backend weights and Service selectors, but does not shift traffic or exercise promotion. Runtime use requires pullable example images and the configured Gateway API resources; see the [example notes](blue-green/README.md). |
| [`same-app-overlays/`](same-app-overlays/) | Same-app dev/staging/prod overlay pattern | Render fixture; environment-specific operational prerequisites still apply. |
| [`gitops/`](gitops/) | GitOps-oriented chart usage example | Describes a workflow; does not execute reconciliation or verify a GitOps controller. |
| [`compose-migration/`](compose-migration/) | Mapping a Compose-style definition into chart values | Migration walkthrough/render fixture; does not perform a live application migration. |

### Full-stack examples

| Example | Evidence and scope | Prerequisites / limits |
|---|---|---|
| [`full-stack-runnable/`](full-stack-runnable/) | Render assertions cover nginx web-to-API proxy configuration, Redis and an independent `verify-store` Job. The Job's Redis `PING` is configured but has **not** been executed by the chart gate; it would prove only Job-to-Service reachability, not API-to-Redis behavior. | Public nginx/Redis images; provisioned `standard` StorageClass; Gateway `public` in `gateway-system`; HPA metrics provider for autoscaling to function. A cluster-wide egress policy may block Job DNS/Redis access. No runtime evidence is claimed. |
| [`full-stack/`](full-stack/) | Extended render fixture for API/frontend, HTTPRoute, storage, ExternalSecret, HPA, PDB, monitoring and network policy resources | Placeholder app image; Gateway `public` in `gateway-system`; `production` ClusterSecretStore with suitable backend/auth; `standard` StorageClass; Prometheus Operator. Render does not prove operator reconciliation, app readiness, or traffic flow. |

## Negative validation fixtures

Negative fixtures are under [`tests/fixtures/negative/`](../tests/fixtures/negative/), not `examples/`. They pin an expected render failure message in `checks.yaml`. Select one using its stable fixture ID, including the directory prefix:

```console
./tests/run-tests.sh tests/fixtures/negative/route-no-parent
./tests/run-tests.sh tests/fixtures/negative/bad-ingress
```

The selector also accepts a unique suffix such as `route-no-parent`; full IDs avoid accidental matches when names overlap. Current route fixtures cover missing/invalid parent references, route kind/field validation and backend reference checks; other fixtures cover general values and resource validation.

## What the checks prove

| Evidence | What it supports | What it does not establish |
|---|---|---|
| Render assertions (`helm lint`, `helm template`, `checks.yaml`, `./tests/run-tests.sh`) | Chart output and asserted manifest fields for fixture values | Kubernetes admission, scheduling, readiness, operator reconciliation or application behavior. |
| API dry-run job (when run in CI) | API server acceptance of rendered positive manifests under that job's ephemeral cluster and installed CRDs | Runtime readiness, traffic flow, backend correctness, or behavior in a target cluster. A job definition/configuration is not evidence that the remote job ran successfully. |
| Runtime observation | Only the explicitly executed operation in the stated cluster and conditions | Not provided by the normal local chart gate; no runtime claim should be inferred from fixture names such as “runnable”. |

## Common prerequisites

- A target cluster needs compatible Kubernetes APIs and authorization; local rendering does not require the fixture's external controllers to be installed.
- PVCs need a provisioned default or named StorageClass. Without provisioning, claims can remain Pending.
- Gateway routes need the CRD for each route kind, a GatewayClass, and matching Gateway/listeners. Rendering alone does not make a route Accepted.
- ExternalSecret/SecretStore, ServiceMonitor/PodMonitor/PrometheusRule, KEDA and other custom resources need their respective CRDs/controllers to reconcile.
- Cluster-scoped resources require `global.allowClusterScopedResources: true` and suitable cluster permissions.
- Images must be pullable by the cluster. Attach pull secrets for private images; replace every `ghcr.io/example/*` or other explicit placeholder before installation.

## License

Apache-2.0 — see [`../LICENSE`](../LICENSE).
