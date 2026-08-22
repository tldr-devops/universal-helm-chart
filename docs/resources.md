# Kubernetes Resources Inventory

Exact inventory of every Kubernetes built-in API and CRD the chart can render. Template authors must use these `apiVersion`/`kind` pairs verbatim. Scope column matters for the cluster-scoped opt-in gate (`global.allowClusterScopedResources: true`).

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
| Ingress | `networking.k8s.io/v1` | Namespaced | `apps.*.ingress`, root `ingresses:` | `ingressClassName`, `tls[]` (`secretName`,`hosts`), `rules[]` (`host`, `http.paths[]`: `pathType` (`Exact`/`Prefix`/`ImplementationSpecific`), `path`, `backend.service.name/port.{number,name}`, `backend.resource`) |
| NetworkPolicy | `networking.k8s.io/v1` | Namespaced | `apps.*.networkPolicies`, shorthand, root `networkPolicies:` | `policyTypes` (`Ingress`/`Egress`), `ingress[]` (`from[]`: `podSelector`/`namespaceSelector`/`ipBlock{cidr,except}`; `ports[]`: `port`,`endPort`,`protocol`), `egress[]` |
| PodDisruptionBudget | `policy/v1` | Namespaced | `apps.*.disruptionBudget` | exactly one of `minAvailable` / `maxUnavailable` (int or `%`), `unhealthyPodEvictionPolicy` (K8s ≥1.26) |
| HorizontalPodAutoscaler | `autoscaling/v2` | Namespaced | `autoscaling.type: HPA` | `scaleTargetRef`, `minReplicas`, `maxReplicas`, `metrics[]` (`Resource{cpu,memory}`, `Pods`, `Object`, `External`, `ContainerResource`), `behavior.scaleUp/scaleDown` |
| Role | `rbac.authorization.k8s.io/v1` | Namespaced | `rbac.roles:` | `rules[]` (`apiGroups`,`resources`,`verbs`,`resourceNames`,`nonResourceURLs`) |
| RoleBinding | `rbac.authorization.k8s.io/v1` | Namespaced | `rbac.roleBindings:` | `roleRef{apiGroup,kind,name}`, `subjects[]` (`kind`,`name`,`namespace`,`apiGroup`) |
| ClusterRole | `rbac.authorization.k8s.io/v1` | **Cluster** 🔒 | `rbac.clusterRoles:` | same as Role |
| ClusterRoleBinding | `rbac.authorization.k8s.io/v1` | **Cluster** 🔒 | `rbac.clusterRoleBindings:` | same as RoleBinding |

🔒 = cluster-scoped → requires explicit opt-in.

## 2. Gateway API (CRD, installed separately)

Chart renders Routes only; never `Gateway`/`GatewayClass`.

| Kind | apiVersion | Status notes | Rendered from |
|---|---|---|---|
| HTTPRoute | `gateway.networking.k8s.io/v1` | GA (Gateway API v1.0+) | `apps.*.routes.http.<name>` |
| GRPCRoute | `gateway.networking.k8s.io/v1` | GA since Gateway API v1.1 | `apps.*.routes.grpc.<name>` |
| TCPRoute | `gateway.networking.k8s.io/v1alpha2` | alpha channel required | `apps.*.routes.tcp.<name>` |
| UDPRoute | `gateway.networking.k8s.io/v1alpha2` | alpha channel required | `apps.*.routes.udp.<name>` |
| TLSRoute | `gateway.networking.k8s.io/v1alpha2` | alpha channel required | `apps.*.routes.tls.<name>` |

Common structure: `parentRefs[] {name, namespace, sectionName, group?, kind?, port?}`, `hostnames[]`, `rules[]`. HTTPRoute rules: `matches[] {path{type,value}, headers, queryParams}`, `filters[]`, `backendRefs[] {group?,kind?,name,port,weight}` (+ optional `timeouts`, `sessionPersistence` in newer channel versions — passed through untouched). Chart shorthands: `port:` infers default backendRef to the app's automatic/explicit service port name; `service.ref` resolves logical services.

## 3. External Secrets Operator (CRD)

| Kind | apiVersion | Scope | Rendered from |
|---|---|---|---|
| ExternalSecret | `external-secrets.io/v1beta1` *(default; `global.externalSecrets.apiVersion` override supports `external-secrets.io/v1` on ESO ≥ 0.17)* | Namespaced | `apps.*.secrets.*.externalSecret`, root `externalSecrets:` |
| SecretStore | `external-secrets.io/v1beta1` | Namespaced | root `secretStores:` |
| ClusterSecretStore | `external-secrets.io/v1beta1` | **Cluster** 🔒 | root `clusterSecretStores:` |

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

## 10. Validation & schema tooling

- Core kinds are validated by kubeconform against built-in schemas.
- CRD schemas come from upstream catalogs when network is available; otherwise CRD-bearing manifests must be skipped (`-ignore-missing-schemas`) and structural checks covered by the local Python harness (`tests/`).
- `values.schema.json` guards the public values API strictly at known levels while keeping escape hatches (`overrides`, `patch`, `extraObjects`, operator-native specs) open-ended.

## 11. Version compatibility matrix

| Chart consumes | Minimum K8s | Note |
|---|---|---|
| batch/v1 Job/CronJob | 1.21+ | CronJob GA |
| policy/v1 PDB | 1.21+ | PDB v1 GA |
| autoscaling/v2 HPA | 1.23+ | HPA v2 GA |
| networking.k8s.io/v1 Ingress pathType | 1.19+ | GA |
| Gateway API v1 HTTPRoute | 1.25+ | GW API 1.0 |
| CronJob timeZone | 1.27+ | field ignored by older apiservers |
