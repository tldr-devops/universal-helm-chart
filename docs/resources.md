# Resource inventory and validation boundaries

This inventory describes Kubernetes objects the chart can render, not what a target cluster serves or accepts. The chart installs no CRDs, controllers, operators, StorageClasses, Gateways, or GatewayClasses. `Chart.yaml` declares `kubeVersion: ">=1.25.0-0"`; that is a Helm chart constraint, not a target-cluster compatibility guarantee. The chart performs no live cluster checks during ordinary rendering.

## Built-in APIs

| Kind / API | Values source | Scope and notable rendered fields |
|---|---|---|
| ConfigMap (`v1`) | `apps.*.configs`, root `configMaps` | Namespaced; `data`, `binaryData`, `immutable`. |
| Service (`v1`) | Automatic from `ports.*.servicePort`; app/root `services` | Namespaced; type, ports, selectors and supported Service fields. StatefulSets may use a headless Service. |
| ServiceAccount (`v1`) | `apps.*.serviceAccount`, root `serviceAccounts` | Namespaced; annotations, imagePullSecrets, token automount setting. |
| PersistentVolumeClaim (`v1`) | Root/app `persistentVolumeClaims`, mount PVC shorthand | Namespaced; access modes, storage class, requested size, volume mode, selector and data-source fields. No PV/provisioner is created. |
| Pod (`v1`) | `apps.*.type: Pod`; workload pod template | Namespaced; chart emits configured PodSpec. |
| Deployment (`apps/v1`) | `apps.*.type: Deployment` (default) | Namespaced; replicas, stable selector/template, strategy and rollout fields. |
| StatefulSet (`apps/v1`) | `apps.*.type: StatefulSet` | Namespaced; replicas, service name, update policy, claim templates and supported retention fields. |
| DaemonSet (`apps/v1`) | `apps.*.type: DaemonSet` | Namespaced; pod template and update strategy. |
| Job (`batch/v1`) | `apps.*.type: Job` | Namespaced; completions, parallelism, retries, deadlines, suspend, TTL, indexed-job fields. Ordinary Jobs omit selector unless `manualSelector: true`. |
| CronJob (`batch/v1`) | `apps.*.type: CronJob` | Namespaced; schedule, concurrency, history, suspend and Job template. `timeZone` needs Kubernetes 1.27+. |
| NetworkPolicy (`networking.k8s.io/v1`) | Root/app `networkPolicies`; app shorthand | Namespaced; ingress/egress, policyTypes, selectors and ports. Enforcement depends on a supporting CNI. |
| PodDisruptionBudget (`policy/v1`) | `apps.*.disruptionBudget` | Namespaced; exactly one of `minAvailable` / `maxUnavailable`; `unhealthyPodEvictionPolicy` needs Kubernetes 1.26+. |
| HorizontalPodAutoscaler (`autoscaling/v2`) | `apps.*.autoscaling.type: HPA` | Namespaced; target, replica bounds, metrics and behavior. Needs suitable metrics support. |
| Role, RoleBinding (`rbac.authorization.k8s.io/v1`) | `rbac.roles`, `rbac.roleBindings` | Namespaced; native rules, subjects and role references. |
| ClusterRole, ClusterRoleBinding (`rbac.authorization.k8s.io/v1`) | `rbac.clusterRoles`, `rbac.clusterRoleBindings` | Cluster-scoped; requires `global.allowClusterScopedResources: true`. |

The chart does not render ordinary plaintext Secrets. Secret fields are references to existing resources, or operator-backed resources described below.

## Optional CRD-backed APIs

| Kind / API | Values source | Prerequisite and notes |
|---|---|---|
| HTTPRoute, GRPCRoute (`gateway.networking.k8s.io/v1`) | `apps.*.routes.http/grpc` | Gateway API CRDs and compatible controller; pre-existing GatewayClass/Gateway. |
| TCPRoute, UDPRoute, TLSRoute (`gateway.networking.k8s.io/v1`) | `apps.*.routes.tcp/udp/tls` | Appropriate experimental CRDs for the selected Gateway API release plus a supporting controller. Served GVK `v1` does not mean these CRDs are in the standard bundle. |
| ExternalSecret, SecretStore, ClusterSecretStore (`external-secrets.io/v1` default) | App `secrets.*.externalSecret`; root `externalSecrets`, `secretStores`, `clusterSecretStores` | External Secrets Operator CRDs; `global.externalSecrets.apiVersion` can override version for older installed CRDs. ClusterSecretStore is cluster-scoped and gated. |
| SealedSecret (`bitnami.com/v1alpha1`) | App `secrets.*.sealedSecret`; root `sealedSecrets` | Sealed Secrets CRD/controller; `encryptedData` contains encrypted blobs, not plaintext. |
| Certificate, Issuer, ClusterIssuer (`cert-manager.io/v1`) | Root `certificates`, `issuers`, `clusterIssuers` | cert-manager CRDs; ClusterIssuer is cluster-scoped and gated. |
| ScaledObject (`keda.sh/v1alpha1`) | `apps.*.autoscaling.type: KEDA` | KEDA CRD/controller and configured trigger sources. Chart maps `minReplicas`/`maxReplicas` to KEDA replica fields. |
| ServiceMonitor, PodMonitor, PrometheusRule (`monitoring.coreos.com/v1`) | Root/app `monitoring` | Prometheus Operator CRDs/controller. |
| CiliumNetworkPolicy (`cilium.io/v2`) | Root/app `ciliumNetworkPolicies` | Cilium CRD/controller. |
| CiliumClusterwideNetworkPolicy (`cilium.io/v2`) | Root `ciliumClusterwideNetworkPolicies` | Cilium CRD/controller; cluster-scoped and gated. |
| Application, ApplicationSet (`argoproj.io/v1alpha1`) | `argocd.applications`, `argocd.applicationSets` | Argo CD CRDs/controllers. These are native passthrough specs; the chart does not operate Argo CD. |

## Gateway API route contract

Every route requires a non-empty `parentRefs` list with a literal Gateway `name`; the chart never renders Gateway or GatewayClass objects. Cross-namespace attachment/backends depend on controller policy. Rendering cannot establish that the referenced Gateway exists or that the Route is accepted; inspect route status after applying.

At render time, route validation requires exactly one traffic definition (`rules` xor `port` shorthand), non-empty native rules and backend references, resolvable chart-managed service refs, and kind-appropriate fields. `service.name` is a literal Service reference and requires a numeric port; `ref` and `name` cannot be combined. TCP/UDP routes reject `hostnames`; GRPCRoute rejects HTTP-only `timeouts` and `sessionPersistence`. Negative route fixtures pin render failure messages and positive route fixtures assert rendered fields. See [values](values.md#gateway-api-routes-opt-in) and [networking](networking.md).

## Validation and compatibility limits

- `./tests/run-tests.sh` discovers chart fixtures, runs lint/template and structural assertions, and checks expected failures. Overlay cases receive base and overlay files together. This local gate requires Helm, Python 3 and PyYAML; it does not access a cluster.
- CI's API dry-run uses selected upstream CRDs and an ephemeral kind API server for positive fixtures. It does not install integration controllers or establish compatibility with a specific target cluster, controller, upstream release, or application. See [CI](../.github/workflows/ci.yml) and [`tests/api_dry_run.py`](../tests/api_dry_run.py).
- The values schema is strict for top-level values and `global`; app-level and operator-native structures remain open-ended. Template validation catches chart-defined constraints, not all API-server or controller errors.
- A local envtest gate is available at `tests/envtest/run.sh`; consult its current prerequisites and procedure. API-server schema/admission checks are not controller, workload, traffic, or target-cluster tests.
- The chart's rendered objects and schema do not prove application startup, readiness, scheduling, routing, policy enforcement, autoscaling, monitoring, operator reconciliation, performance, or data recovery. Validate the exact values, chart version, APIs, controllers, and platform in a representative environment before relying on them.

For a manual read-only API-availability check, render an inventory and use [`tools/check-prereqs.py`](../tools/check-prereqs.py) with explicit `--context` and `--inventory`; it does not use the current kubectl context implicitly and checks API availability only. See [troubleshooting](troubleshooting.md), [upgrades](upgrades.md), [storage](storage.md), and [production readiness](production.md) for operational guidance.
