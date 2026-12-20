# Values schema reference

Generated from [`values.schema.json`](../values.schema.json) and [`values.yaml`](../values.yaml) by `tools/generate-values-reference.py`. Do not edit this table by hand; `--check` verifies it is current.

This is a mechanical inventory, not the authoritative usage guide. See [`values.md`](values.md) for merge semantics, examples, render-time behavior, and guidance. In particular, maps deep-merge and lists replace during Helm coalescing; this table does not describe every runtime constraint. Dynamic named-map entries use `<name>` and app defaults are not listed because app names vary.

| Path | Type | Default | Required | Description |
|---|---|---|---|---|
| `apps` | object | {} | — | Workload map keyed by app name. Presence of a key enables a workload; there is no enabled flag. Established keys are typed below for IDE completion; all other keys pass through unchanged (additionalProperties). Render-time validation in templates enforces stricter rules (mutual exclusivity, required fields, port/mount/route shapes). |
| `apps.<name>` | object | — | — | A named app. Established chart interfaces are typed below; unknown keys remain accepted as Kubernetes-native or passthrough configuration. |
| `apps.<name>.affinity` | object | — | — | Pod affinity (replaces global when set). |
| `apps.<name>.annotations` | object | — | — | Workload-level annotations. |
| `apps.<name>.args` | array | — | — | Container command arguments. |
| `apps.<name>.automountServiceAccountToken` | boolean | — | — | Whether to automount the service account token. |
| `apps.<name>.autoscaling` | object | — | — | Autoscaling: {type: HPA\|KEDA, minReplicas, maxReplicas, metrics[]}. Exactly one of HPA or KEDA. |
| `apps.<name>.command` | array | — | — | Container entrypoint override. |
| `apps.<name>.configs` | object | — | — | ConfigMap map: {data:{...}} or {binaryData:{...}}. |
| `apps.<name>.containerSecurityContext` | object | — | — | App-level container security defaults, between global.containerSecurityContext and containers.<name>.securityContext; does not affect Pod securityContext. |
| `apps.<name>.containers` | object | — | — | Explicit multi-container map (mutually exclusive with implicit image-level fields: image, command, args, ports, env, envFrom, mounts, resources, probes, lifecycle, workingDir). |
| `apps.<name>.disruptionBudget` | object | null | — | — | PodDisruptionBudget: {minAvailable\|maxUnavailable}; null removes an inherited budget. |
| `apps.<name>.dnsConfig` | object | — | — | Pod DNS config. |
| `apps.<name>.dnsPolicy` | string | — | — | Pod DNS policy. |
| `apps.<name>.enableServiceLinks` | boolean | — | — | Enable Kubernetes service links. |
| `apps.<name>.env` | object | — | — | Environment variables (scalar, {value}, {secret:{ref,key}}, {config:{ref,key}}, {fieldRef}, or native valueFrom). Map deep-merged per key with global.env; app/container value wins per key. |
| `apps.<name>.envFrom` | array | — | — | List of envFrom sources: {config:{ref\|name}}, {secret:{ref\|name}}, or native configMapRef/secretRef entries. Read at app/container level only. |
| `apps.<name>.extraObjects` | array | — | — | App-scoped arbitrary Kubernetes objects (passthrough). |
| `apps.<name>.hostAliases` | array | — | — | Pod host aliases. |
| `apps.<name>.hostIPC` | boolean | — | — | IPC namespace sharing. |
| `apps.<name>.hostNetwork` | boolean | — | — | Pod host networking. |
| `apps.<name>.hostPID` | boolean | — | — | PID namespace sharing. |
| `apps.<name>.image` | string | object | — | — | Container image as a string (repo:tag or repo@digest) or {repository, tag, digest, pullPolicy}. Global imageRegistry prefixes images without an explicit registry host; digest wins over tag. |
| `apps.<name>.initContainers` | object | — | — | Init container map (same container schema as the implicit main container). |
| `apps.<name>.lifecycle` | object | — | — | Container lifecycle hooks ({postStart, preStop}). |
| `apps.<name>.monitoring` | object | — | — | Monitoring: {serviceMonitors, podMonitors, prometheusRules}. |
| `apps.<name>.mounts` | object | — | — | Named mount map: mountName -> {path, readOnly?, subPath?, subPathExpr?, exactly one source among pvc/config/secret/emptyDir/volume/raw}. Path must be absolute. |
| `apps.<name>.networkPolicies` | object | — | — | Full NetworkPolicy map (open-ended passthrough). |
| `apps.<name>.networkPolicy` | object | — | — | NetworkPolicy shorthand: {defaultDeny, ingress[], egress[]}. |
| `apps.<name>.nodeSelector` | object | — | — | Pod nodeSelector (deep-merged with global.nodeSelector). |
| `apps.<name>.overrides` | object | — | — | {metadata, workload, pod} deep-merge patches applied to the generated document. |
| `apps.<name>.patches` | array | — | — | App-scoped patch operations (same shape as root patches). |
| `apps.<name>.persistentVolumeClaims` | object | — | — | PVC map: {size, storageClass?, accessMode[s]?} or {ref\|name}. |
| `apps.<name>.podAnnotations` | object | — | — | Pod template annotations. |
| `apps.<name>.ports` | object | — | — | Named port map: portName -> {containerPort, protocol?, appProtocol?, servicePort?}. Port names must be valid IANA service names (lowercase alnum/hyphen, max 15 chars, no leading/trailing hyphen). Render-time validation enforces containerPort range [1,65535]. |
| `apps.<name>.priorityClassName` | string | — | — | Pod priority class name. |
| `apps.<name>.probes` | object | — | — | Probe definitions: {liveness, readiness, startup}. Each is a native Kubernetes probe object. |
| `apps.<name>.replicas` | integer | — | — | Replica count for Deployment/StatefulSet/DaemonSet workloads. |
| `apps.<name>.resources` | object | — | — | Container resource limits/requests (deep-merged with global.resources). |
| `apps.<name>.restartPolicy` | string | — | — | Pod/Job restart policy (Kind-specific constraints apply at render time). |
| `apps.<name>.routes` | object | — | — | Gateway API routes map keyed by kind (http, grpc, tcp, udp, tls). Each kind contains a non-empty map of named routes. The chart renders Routes only; it never creates Gateways. |
| `apps.<name>.runtimeClassName` | string | — | — | Pod runtime class name. |
| `apps.<name>.schedulerName` | string | — | — | Pod scheduler name. |
| `apps.<name>.secrets` | object | — | — | Secret map: {externalSecret:{...}} or {sealedSecret:{...}}. |
| `apps.<name>.securityContext` | object | — | — | Pod-level securityContext (deep-merged with global.securityContext). |
| `apps.<name>.serviceAccount` | object | — | — | ServiceAccount configuration: {annotations:{...}}. |
| `apps.<name>.serviceAccountName` | string | — | — | Explicit ServiceAccount name (overrides generated). |
| `apps.<name>.services` | object | — | — | Additional Service resources for this app (open-ended passthrough). |
| `apps.<name>.terminationGracePeriodSeconds` | integer | — | — | Pod termination grace period in seconds. |
| `apps.<name>.tolerations` | array | — | — | Pod tolerations (replaces global when set). |
| `apps.<name>.topologySpreadConstraints` | array | — | — | Pod topology spread constraints (replaces global when set). |
| `apps.<name>.type` | string | — | — | Workload kind: Deployment, StatefulSet, DaemonSet, Job, CronJob, or Pod (default Deployment). Render-time validation restricts to these six. |
| `apps.<name>.volumes` | object | — | — | Canonical volume map referenced by mounts.*.volume.ref. |
| `apps.<name>.workingDir` | string | — | — | Container working directory. |
| `argocd` | object | {"applicationSets":{},"applications":{}} | — | Argo CD application definitions. |
| `argocd.applicationSets` | object | {} | — | ApplicationSet definitions (open-ended passthrough). |
| `argocd.applications` | object | {} | — | Application definitions (open-ended passthrough). |
| `certificates` | object | {} | — | cert-manager Certificate definitions (open-ended passthrough). |
| `certificates.<name>` | object | — | — |  |
| `ciliumClusterwideNetworkPolicies` | object | {} | — | CiliumClusterwideNetworkPolicy definitions (open-ended passthrough). |
| `ciliumClusterwideNetworkPolicies.<name>` | object | — | — |  |
| `ciliumNetworkPolicies` | object | {} | — | CiliumNetworkPolicy definitions (open-ended passthrough). |
| `ciliumNetworkPolicies.<name>` | object | — | — |  |
| `clusterIssuers` | object | {} | — | cert-manager ClusterIssuer definitions (open-ended passthrough). |
| `clusterIssuers.<name>` | object | — | — |  |
| `clusterSecretStores` | object | {} | — | ClusterSecretStore definitions (open-ended passthrough). |
| `clusterSecretStores.<name>` | object | — | — |  |
| `compose` | object | {} | — | Compose frontend, normalized into the same app model (presence enables; no enabled flag). |
| `compose.configs` | object | — | — | Named Compose configs (inline content). |
| `compose.secrets` | object | — | — | Named Compose secrets (external only). |
| `compose.services` | object | — | — | Compose services (image, entrypoint/command, user, environment, ports, expose, volumes, configs, secrets, healthcheck, deploy.replicas/resources, restart). |
| `compose.volumes` | object | — | — | Named Compose volumes. |
| `configMaps` | object | {} | — | Root-level ConfigMap definitions (open-ended passthrough). |
| `configMaps.<name>` | object | — | — |  |
| `externalSecrets` | object | {} | — | ExternalSecret definitions (open-ended passthrough). |
| `externalSecrets.<name>` | object | — | — |  |
| `extraObjects` | array | [] | — | Arbitrary Kubernetes objects appended to the release (passthrough; lists replace on merge). |
| `global` | object | {"affinity":{},"allowClusterScopedResources":false,"annotations":{},"containerSecurityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},"crdApiVersions":{"argoproj.io":{"Application":"v1alpha1","ApplicationSet":"v1alpha1"},"bitnami.com":{"SealedSecret":"[REDACTED]"},"cert-manager.io":{"Certificate":"v1","ClusterIssuer":"v1","Issuer":"v1"},"cilium.io":{"CiliumClusterwideNetworkPolicy":"v2","CiliumNetworkPolicy":"v2"},"external-secrets.io":"[REDACTED]","gateway.networking.k8s.io":{"GRPCRoute":"v1","HTTPRoute":"v1","TCPRoute":"v1","TLSRoute":"v1","UDPRoute":"v1"},"keda.sh":{"ScaledObject":"v1alpha1"},"monitoring.coreos.com":{"PodMonitor":"v1","PrometheusRule":"v1","ServiceMonitor":"v1"}},"env":{},"envFrom":[],"externalSecrets":"[REDACTED]","fullnameOverride":"","imagePullSecrets":[],"imageRegistry":"","labels":{},"nameOverride":"","namespace":"","nodeSelector":{},"priorityClassName":"","resources":{},"runtimeClassName":"","securityContext":{},"storageClass":"","terminationGracePeriodSeconds":30,"tolerations":[],"topologySpreadConstraints":[]} | — | Cluster-wide defaults applied to every app unless overridden per app. |
| `global.affinity` | object | {} | — | Scheduling default; replaced wholesale by app-level value when set. |
| `global.allowClusterScopedResources` | boolean | false | — | Gate for ClusterRole/Binding, ClusterSecretStore, ClusterIssuer, CiliumClusterwideNetworkPolicy. |
| `global.annotations` | object | {} | — | Annotations added to every generated object. |
| `global.containerSecurityContext` | object | {"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}} | — | Container securityContext defaults (allowPrivilegeEscalation:false, drop ALL). |
| `global.crdApiVersions` | object | {"argoproj.io":{"Application":"v1alpha1","ApplicationSet":"v1alpha1"},"bitnami.com":{"SealedSecret":"[REDACTED]"},"cert-manager.io":{"Certificate":"v1","ClusterIssuer":"v1","Issuer":"v1"},"cilium.io":{"CiliumClusterwideNetworkPolicy":"v2","CiliumNetworkPolicy":"v2"},"external-secrets.io":"[REDACTED]","gateway.networking.k8s.io":{"GRPCRoute":"v1","HTTPRoute":"v1","TCPRoute":"v1","TLSRoute":"v1","UDPRoute":"v1"},"keda.sh":{"ScaledObject":"v1alpha1"},"monitoring.coreos.com":{"PodMonitor":"v1","PrometheusRule":"v1","ServiceMonitor":"v1"}} | — | Custom-resource API versions keyed by API group, then Kubernetes kind. |
| `global.crdApiVersions.<name>` | object | — | — |  |
| `global.env` | object | {} | — | Deep-merged per key into every container; app/container value wins per key. |
| `global.envFrom` | array | [] | — | Declared for symmetry with env; not consumed by current templates — set envFrom per app/container instead. |
| `global.externalSecrets` | object | "[REDACTED]" | — | External Secrets Operator configuration shared by ExternalSecret, SecretStore, and ClusterSecretStore. |
| `global.externalSecrets.apiVersion` | string | "" | — | API version shared by ExternalSecret, SecretStore, and ClusterSecretStore; override only when targeting older ESO CRDs. |
| `global.fullnameOverride` | string | "" | — | Replace the full generated name of every resource. |
| `global.imagePullSecrets` | array | [] | — | Pod-level pull secrets (string or {name} entries). |
| `global.imageRegistry` | string | "" | — | Prefix images lacking an explicit registry host. |
| `global.labels` | object | {} | — | Labels added to every generated object (user labels win over standard). |
| `global.nameOverride` | string | "" | — | Replace the base prefix of every generated name (<P>-<app>[-<resource>]). |
| `global.namespace` | string | "" | — | Target namespace for all generated resources. |
| `global.nodeSelector` | object | {} | — | Scheduling default; deep-merged with app value. |
| `global.priorityClassName` | string | "" | — | Pod priority class name. |
| `global.resources` | object | {} | — | Default container resources (deep-merged). |
| `global.runtimeClassName` | string | "" | — | Pod runtime class name. |
| `global.securityContext` | object | {} | — | Pod-level securityContext defaults. |
| `global.storageClass` | string | "" | — | Default for PVCs / volumeClaimTemplates ("-" disables). |
| `global.terminationGracePeriodSeconds` | integer | number | 30 | — | Pod termination grace period in seconds. |
| `global.tolerations` | array | [] | — | Scheduling default; replaced wholesale by app-level value when set. |
| `global.topologySpreadConstraints` | array | [] | — | Scheduling default; replaced wholesale by app-level value when set. |
| `issuers` | object | {} | — | cert-manager Issuer definitions (open-ended passthrough). |
| `issuers.<name>` | object | — | — |  |
| `monitoring` | object | {"podMonitors":{},"prometheusRules":{},"serviceMonitors":{}} | — | Prometheus monitoring definitions. |
| `monitoring.podMonitors` | object | {} | — | PodMonitor definitions (open-ended passthrough). |
| `monitoring.prometheusRules` | object | {} | — | PrometheusRule definitions (open-ended passthrough). |
| `monitoring.serviceMonitors` | object | {} | — | ServiceMonitor definitions (open-ended passthrough). |
| `networkPolicies` | object | {} | — | NetworkPolicy definitions (open-ended passthrough). |
| `networkPolicies.<name>` | object | — | — |  |
| `patches` | array | [] | — | Release-level JSON Merge Patch / JSON Patch (json6902) operations applied last to matching generated documents (lists replace; later patches win). |
| `patches.[].patch` | — | — | — | Merge: object body. json6902: non-empty op list; array-element operations are rejected. |
| `patches.[].target` | object | — | yes |  |
| `patches.[].target.app` | string | — | — | App name filter (optional). |
| `patches.[].target.kind` | string | — | yes | Resource kind filter (required). |
| `patches.[].target.name` | string | — | — | Resource name filter (optional). |
| `patches.[].type` | — | — | — | Patch type: merge (JSON Merge Patch) or json6902 (JSON Patch). |
| `persistentVolumeClaims` | object | {} | — | Root-level PVC definitions (open-ended passthrough). |
| `persistentVolumeClaims.<name>` | object | — | — |  |
| `rbac` | object | {"clusterRoleBindings":{},"clusterRoles":{},"roleBindings":{},"roles":{}} | — | RBAC roles and bindings. |
| `rbac.clusterRoleBindings` | object | {} | — | ClusterRoleBinding definitions (open-ended passthrough). |
| `rbac.clusterRoles` | object | {} | — | ClusterRole definitions (open-ended passthrough). |
| `rbac.roleBindings` | object | {} | — | RoleBinding definitions (open-ended passthrough). |
| `rbac.roles` | object | {} | — | Role definitions (open-ended passthrough). |
| `sealedSecrets` | object | {} | — | SealedSecret definitions (open-ended passthrough). |
| `sealedSecrets.<name>` | object | — | — |  |
| `secretStores` | object | {} | — | SecretStore definitions (open-ended passthrough). |
| `secretStores.<name>` | object | — | — |  |
| `serviceAccounts` | object | {} | — | Root-level ServiceAccount definitions (open-ended passthrough). |
| `serviceAccounts.<name>` | object | — | — |  |
| `services` | object | {} | — | Root-level Service definitions (open-ended passthrough). |
| `services.<name>` | object | — | — |  |

## Open-ended passthrough

`apps.<name>` intentionally accepts additional keys beyond its documented properties; app-level and operator-native structures pass through for Kubernetes/operator-specific configuration. The chart types established interfaces for editor support, while render-time template validation may impose additional constraints. Other schema nodes marked `additionalProperties` likewise admit the documented open-ended resources. This flexibility is intentional, not an omission in this table.
