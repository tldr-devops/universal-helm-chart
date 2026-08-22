# Universal Application Helm Chart

## Technical Specification and Implementation Plan

## 1. Goal

Develop a universal deployable Helm chart for describing and deploying arbitrary application stacks in Kubernetes.

The chart must:

* support all common Kubernetes workload types;
* support one or multiple containers per workload;
* support init containers;
* support Services, Ingress and Gateway API Routes;
* support storage, ConfigMaps and secret providers;
* support autoscaling;
* support monitoring integrations;
* support NetworkPolicy and Cilium policies;
* support common operator CRDs;
* support arbitrary Kubernetes manifests and CRDs;
* support deep overrides and generic patches;
* provide a Docker Compose-compatible frontend;
* minimize Kubernetes boilerplate;
* keep advanced Kubernetes functionality available without requiring chart forks.

The chart should be usable both for simple applications and complex multi-component systems.

---

# 2. Core architectural principle

The primary abstraction is:

```yaml
apps:
  <app-name>:
    ...
```

Each `apps.<name>` represents **one Kubernetes workload / Pod template**, not one container.

Examples:

```yaml
apps:
  frontend:
    ...

  api:
    ...

  worker:
    ...

  migration:
    type: Job
    ...
```

A workload may contain:

* one implicit main container;
* multiple explicit containers;
* init containers;
* related Services;
* Routes;
* ConfigMaps;
* Secrets;
* PVCs;
* monitoring resources;
* autoscaling resources;
* policies.

---

# 3. Design principles

## 3.1 Application-centric API

Resources belonging to one application component should be colocated.

Preferred:

```yaml
apps:
  api:
    image: example/api

    services:
      main: {}

    routes:
      http:
        public: {}

    monitoring:
      ...
```

Instead of:

```yaml
deployments:
  api: {}

services:
  api: {}

routes:
  api: {}

serviceMonitors:
  api: {}
```

This keeps the entire logical application component in one place.

---

## 3.2 Kubernetes-first

The main API follows Kubernetes concepts.

Docker Compose support is implemented as an independent frontend:

```yaml
apps: {}

compose: {}
```

The `compose:` namespace must not conflict with `apps:` or root Kubernetes resources.

---

## 3.3 Progressive disclosure

The API should support three levels.

### Simple

```yaml
apps:
  api:
    image: ghcr.io/example/api:1.0
```

### Intermediate

```yaml
apps:
  api:
    replicas: 3

    image: ghcr.io/example/api:1.0

    ports:
      http:
        containerPort: 8080
        servicePort: 80
```

### Advanced

```yaml
apps:
  api:
    containers:
      api:
        ...

      envoy:
        ...

    overrides:
      workload: {}
      pod: {}
```

Users should not need to write Kubernetes boilerplate unless they require advanced behavior.

---

# 4. Top-level values structure

Target structure:

```yaml
global: {}

apps: {}

compose: {}

configMaps: {}
persistentVolumeClaims: {}
services: {}
serviceAccounts: {}

externalSecrets: {}
sealedSecrets: {}
certificates: {}

rbac: {}
networkPolicies: {}
ciliumNetworkPolicies: {}

monitoring: {}
argocd: {}

extraObjects: []

patches: []
```

There is no:

```yaml
kubernetes:
```

wrapper.

---

# 5. Global configuration

All chart-wide defaults belong under:

```yaml
global:
```

Example:

```yaml
global:
  nameOverride: ""
  fullnameOverride: ""

  namespace: ""

  labels: {}
  annotations: {}

  imageRegistry: ""
  imagePullSecrets: []

  storageClass: ""

  env: {}
  envFrom: []

  resources: {}

  securityContext: {}

  containerSecurityContext:
    allowPrivilegeEscalation: false
    capabilities:
      drop:
        - ALL

  nodeSelector: {}
  tolerations: []
  affinity: {}
  topologySpreadConstraints: []

  priorityClassName: ""
  runtimeClassName: ""

  terminationGracePeriodSeconds: 30

  allowClusterScopedResources: false
```

Inheritance:

```text
hardcoded chart defaults
        ↓
global
        ↓
apps.<name>
        ↓
container/resource-specific configuration
        ↓
overrides
        ↓
patches
```

---

# 6. Resource activation model

Named resources are enabled by presence.

Example:

```yaml
apps:
  api:
    ...

  worker:
    ...
```

Both exist because their dictionary keys exist.

Do not use:

```yaml
enabled: true
```

for normal dictionary resources.

Absence means disabled.

---

# 7. Workload types

Supported types:

```text
Deployment
StatefulSet
DaemonSet
Job
CronJob
Pod
```

Default:

```text
type omitted → Deployment
```

Simple Deployment:

```yaml
apps:
  api:
    image: ghcr.io/example/api:1.0
```

Equivalent conceptual output:

```text
Deployment
└── Pod
    └── Container api
```

Explicit:

```yaml
apps:
  migration:
    type: Job
    image: ghcr.io/example/api:1.0
```

---

# 8. Workload-specific options

Workload-specific keys live directly inside `apps.<name>`.

## Deployment

```yaml
apps:
  api:
    type: Deployment

    replicas: 3

    strategy:
      type: RollingUpdate
      rollingUpdate:
        maxUnavailable: 0
        maxSurge: 1

    minReadySeconds: 5
    revisionHistoryLimit: 5
    progressDeadlineSeconds: 600
```

## StatefulSet

```yaml
apps:
  postgres:
    type: StatefulSet

    replicas: 3

    serviceName: headless

    podManagementPolicy: Parallel

    updateStrategy:
      type: RollingUpdate

    volumeClaimTemplates: {}
```

## DaemonSet

```yaml
apps:
  node-agent:
    type: DaemonSet

    updateStrategy:
      type: RollingUpdate
```

## Job

```yaml
apps:
  migration:
    type: Job

    backoffLimit: 3
    completions: 1
    parallelism: 1
    ttlSecondsAfterFinished: 3600
```

## CronJob

```yaml
apps:
  cleanup:
    type: CronJob

    schedule: "0 3 * * *"
    timeZone: Europe/Warsaw

    concurrencyPolicy: Forbid

    successfulJobsHistoryLimit: 3
    failedJobsHistoryLimit: 3
```

## Pod

```yaml
apps:
  toolbox:
    type: Pod
    restartPolicy: Never

    image: alpine:3.22

    command:
      - sleep
      - infinity
```

---

# 9. Single-container shorthand

The most common application does not need a `containers:` section.

Example:

```yaml
apps:
  api:
    image: ghcr.io/example/api:1.0

    command:
      - /app/server

    ports:
      http: 8080

    env:
      LOG_LEVEL: info

    resources:
      requests:
        cpu: 100m
        memory: 128Mi
```

These fields describe the implicit main container.

Logical container name defaults to the app name.

---

# 10. Multi-container mode

When multiple containers are required:

```yaml
apps:
  api:

    containers:

      api:
        image: ghcr.io/example/api:1.0

      envoy:
        image: envoyproxy/envoy:v1.35

      otel:
        image: otel/opentelemetry-collector:0.135
```

`containers:` and app-level single-container fields must not be used simultaneously.

Schema validation should reject ambiguous configurations.

---

# 11. Init containers

```yaml
apps:
  api:

    image: ghcr.io/example/api:1.0

    initContainers:

      migration:
        image: ghcr.io/example/api:1.0

        command:
          - /app/migrate
```

Init container schema should reuse as much of the normal container schema as possible.

---

# 12. PodSpec configuration

There is no dedicated:

```yaml
pod:
```

wrapper.

Common PodSpec fields are placed directly inside the app:

```yaml
apps:
  api:

    image: example/api

    serviceAccountName: api

    automountServiceAccountToken: false

    nodeSelector: {}

    tolerations: []

    affinity: {}

    topologySpreadConstraints: []

    priorityClassName: ""

    runtimeClassName: ""

    schedulerName: ""

    terminationGracePeriodSeconds: 30

    dnsPolicy: ClusterFirst

    dnsConfig: {}

    hostAliases: []

    hostNetwork: false
    hostPID: false
    hostIPC: false

    securityContext: {}
```

Advanced unmodeled PodSpec fields remain available through:

```yaml
overrides:
  pod: {}
```

---

# 13. Container images

Support compact syntax:

```yaml
image: ghcr.io/example/api:1.2.3
```

And structured syntax:

```yaml
image:
  repository: ghcr.io/example/api
  tag: "1.2.3"
  digest: ""
  pullPolicy: IfNotPresent
```

If digest exists, it takes precedence:

```text
repository@sha256:...
```

Global registry override should be supported where possible.

---

# 14. Ports

Scalar shorthand:

```yaml
ports:
  http: 8080
```

Equivalent to:

```yaml
ports:
  http:
    containerPort: 8080
```

Advanced:

```yaml
ports:
  http:
    containerPort: 8080
    protocol: TCP
```

---

# 15. Automatic Service generation

A port may request automatic Service exposure:

```yaml
ports:
  http:
    containerPort: 8080
    servicePort: 80
```

This automatically creates a default Service for the app.

Conceptually:

```text
container port 8080
       ↓
Service port 80
```

Explicit Services remain available for complex use cases.

---

# 16. Explicit Services

```yaml
apps:
  api:

    services:

      main:
        type: ClusterIP

        ports:
          http:
            port: 80
            targetPort: http

      metrics:
        type: ClusterIP

        ports:
          metrics:
            port: 9090
            targetPort: metrics
```

Support:

```text
ClusterIP
NodePort
LoadBalancer
ExternalName
Headless
```

Advanced native Service fields should also be supported.

---

# 17. Local references

Introduce one consistent rule.

## `ref`

Logical resource managed by the chart.

Example:

```yaml
persistentVolumeClaim:
  ref: data
```

means:

```text
apps.<current-app>.persistentVolumeClaims.data
```

## `name`

Literal Kubernetes resource name.

Example:

```yaml
persistentVolumeClaim:
  name: externally-created-pvc
```

This convention applies to:

```text
ConfigMap
Secret
PVC
Service
ServiceAccount
Certificate-related references
monitoring targets
other chart-managed resources
```

---

# 18. Volumes

Canonical advanced model:

```yaml
apps:
  api:

    volumes:

      data:
        persistentVolumeClaim:
          ref: data

      config:
        configMap:
          ref: application

      cache:
        emptyDir: {}
```

Containers reference logical volume names.

---

# 19. Unified mounts

Do not create separate:

```text
mounts
secretMounts
configMounts
```

Use one unified `mounts:` API.

Example:

```yaml
apps:
  api:

    mounts:

      data:
        path: /data

        pvc:
          ref: data

      config:
        path: /etc/app/config.yaml

        config:
          ref: application
          key: config.yaml

      tls:
        path: /etc/tls
        readOnly: true

        secret:
          ref: tls

      cache:
        path: /cache

        emptyDir: {}
```

The chart automatically generates:

```text
PVC / ConfigMap / Secret reference
        ↓
Pod volume
        ↓
Container volumeMount
```

---

# 20. Multi-container mounts

For explicit containers:

```yaml
apps:
  api:

    volumes:

      shared:
        emptyDir: {}

    containers:

      api:
        image: example/api

        mounts:

          shared:
            path: /data

      sidecar:
        image: example/sidecar

        mounts:

          shared:
            path: /shared
            readOnly: true
```

---

# 21. PVC shorthand

Simple:

```yaml
persistentVolumeClaims:

  data:
    size: 10Gi
```

With options:

```yaml
persistentVolumeClaims:

  data:
    size: 10Gi
    storageClass: fast
    accessMode: ReadWriteOnce
```

Advanced escape hatch:

```yaml
persistentVolumeClaims:

  data:
    size: 10Gi

    overrides:
      spec: {}
```

The shorthand normalizes to standard PVC fields.

---

# 22. Config abstraction

Inside an app, prefer:

```yaml
configs:
```

instead of exposing only raw `configMaps`.

Example:

```yaml
apps:
  api:

    configs:

      application:

        data:
          config.yaml: |
            server:
              listen: ":8080"

      environment:

        data:
          LOG_LEVEL: info
          FEATURE_A: "true"
```

Internally this normally generates ConfigMaps.

Raw root-level `configMaps:` remains available for shared or advanced resources.

---

# 23. Secrets abstraction

App-local secrets should be grouped by logical Secret outcome:

```yaml
apps:
  api:

    secrets:

      database:

        externalSecret:
          secretStoreRef:
            name: production
            kind: ClusterSecretStore

          data:
            password:
              remoteRef:
                key: production/database
                property: password

      api-token:

        sealedSecret:
          encryptedData:
            TOKEN: AgB...
```

The consumer does not need to know which operator created the Kubernetes Secret.

---

# 24. Secret consumption in environment

Shorthand:

```yaml
env:

  DATABASE_PASSWORD:

    secret:
      ref: database
      key: password
```

External Secret:

```yaml
env:

  DATABASE_PASSWORD:

    secret:
      name: existing-database
      key: password
```

Normal scalar environment value:

```yaml
env:
  LOG_LEVEL: info
```

---

# 25. `envFrom`

Shorthand:

```yaml
envFrom:

  - config:
      ref: environment

  - secret:
      ref: database
```

Literal resources:

```yaml
envFrom:

  - config:
      name: shared-config

  - secret:
      name: existing-secret
```

---

# 26. No plaintext Secret generation

Normal values API must not encourage:

```yaml
password: plaintext
```

Supported mechanisms:

* existing Kubernetes Secret;
* External Secrets Operator;
* Sealed Secrets;
* arbitrary secret operator through `extraObjects`.

If native Secret generation is ever implemented, it must require explicit unsafe opt-in.

---

# 27. External Secrets Operator

First-class support for:

```text
ExternalSecret
SecretStore
ClusterSecretStore
```

Example:

```yaml
apps:
  api:

    secrets:

      database:

        externalSecret:

          refreshInterval: 1h

          secretStoreRef:
            name: production
            kind: ClusterSecretStore

          data:

            password:
              remoteRef:
                key: production/database
                property: password
```

Cluster-scoped resources require:

```yaml
global:
  allowClusterScopedResources: true
```

---

# 28. Sealed Secrets

Example:

```yaml
apps:
  api:

    secrets:

      token:

        sealedSecret:

          encryptedData:
            TOKEN: AgB...
```

Only encrypted values are allowed.

The chart does not perform encryption.

---

# 29. Ingress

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

                backend:
                  service:
                    ref: main

                  port: http

        tls:

          - secretName: api-tls

            hosts:
              - api.example.com
```

Traditional Ingress remains first-class.

---

# 30. Gateway API

The chart does not create `GatewayClass`.

By default it does not create Gateway resources.

It creates Routes targeting existing Gateways.

Required types:

```text
HTTPRoute
GRPCRoute
TCPRoute
UDPRoute
TLSRoute
```

Structure:

```yaml
routes:

  http: {}

  grpc: {}

  tcp: {}

  udp: {}

  tls: {}
```

---

# 31. HTTPRoute

```yaml
apps:
  api:

    routes:

      http:

        public:

          parentRefs:

            - name: public
              namespace: gateway-system
              sectionName: https

          hostnames:
            - api.example.com

          port: http
```

When `port:` is provided and only the default app Service is needed, backend may be inferred.

Advanced:

```yaml
routes:

  http:

    public:

      parentRefs:
        - name: public
          namespace: gateway-system

      hostnames:
        - api.example.com

      rules:

        - matches:

            - path:
                type: PathPrefix
                value: /api

          filters: []

          backendRefs:

            - service:
                ref: main

              port: http
              weight: 100
```

---

# 32. Other Gateway API routes

## GRPCRoute

```yaml
routes:
  grpc:
    public:
      parentRefs: []
      hostnames: []
      rules: []
```

## TCPRoute

```yaml
routes:
  tcp:
    database:
      parentRefs: []
      rules: []
```

## UDPRoute

```yaml
routes:
  udp:
    dns:
      parentRefs: []
      rules: []
```

## TLSRoute

```yaml
routes:
  tls:
    passthrough:
      parentRefs: []
      hostnames: []
      rules: []
```

Native Gateway API structures should be preserved where possible instead of heavily abstracting them.

---

# 33. Autoscaling

Use one autoscaling object per app.

## HPA

```yaml
apps:
  api:

    autoscaling:
      type: HPA

      minReplicas: 3
      maxReplicas: 20

      metrics: []

      behavior: {}
```

## KEDA

```yaml
apps:
  worker:

    autoscaling:
      type: KEDA

      minReplicas: 1
      maxReplicas: 50

      pollingInterval: 30
      cooldownPeriod: 300

      triggers: []
```

HPA and KEDA on the same workload should normally be rejected.

---

# 34. PodDisruptionBudget

```yaml
apps:
  api:

    disruptionBudget:
      minAvailable: 2
```

or:

```yaml
disruptionBudget:
  maxUnavailable: 1
```

Invalid combinations should fail validation.

---

# 35. Monitoring

Support first-class:

```text
ServiceMonitor
PodMonitor
PrometheusRule
```

Simple shorthand:

```yaml
apps:
  api:

    monitoring:

      metrics:
        port: metrics
```

This may automatically produce a ServiceMonitor.

Advanced:

```yaml
monitoring:

  serviceMonitors:

    metrics:

      service:
        ref: metrics

      endpoints:

        - port: metrics
          path: /metrics
          interval: 30s

  podMonitors: {}

  prometheusRules: {}
```

---

# 36. NetworkPolicy

Native advanced mode:

```yaml
apps:
  api:

    networkPolicies:

      default:

        policyTypes:
          - Ingress
          - Egress

        ingress: []
        egress: []
```

Optional shorthand:

```yaml
networkPolicy:
  defaultDeny: true
```

Application-aware references may be supported:

```yaml
networkPolicy:

  ingress:

    - fromApp: frontend
      ports:
        - http

  egress:

    - toApp: postgres
      ports:
        - postgres
```

These normalize to selectors generated from stable application labels.

---

# 37. Cilium

First-class optional support:

```yaml
ciliumNetworkPolicies: {}
```

At root level also support:

```yaml
ciliumClusterwideNetworkPolicies: {}
```

Cluster-wide resources require explicit opt-in.

The chart should not attempt to redesign the entire Cilium CRD API.

---

# 38. ServiceAccount

App-local generated ServiceAccount should be easy:

```yaml
apps:
  api:

    serviceAccount:
      annotations: {}
      automountServiceAccountToken: false
```

Presence of `serviceAccount:` creates and attaches the ServiceAccount.

For existing ServiceAccount:

```yaml
serviceAccountName: existing-api
```

This keeps generated and external cases explicit.

---

# 39. RBAC

Root-level:

```yaml
rbac:

  roles: {}

  roleBindings: {}

  clusterRoles: {}

  clusterRoleBindings: {}
```

App-local RBAC may also be supported where it clearly belongs to one ServiceAccount.

ClusterRole and ClusterRoleBinding require cluster-scoped opt-in.

---

# 40. cert-manager

First-class support:

```yaml
certificates: {}
```

And optionally:

```yaml
issuers: {}
clusterIssuers: {}
```

Example:

```yaml
certificates:

  api:

    secretName: api-tls

    dnsNames:
      - api.example.com

    issuerRef:
      name: letsencrypt
      kind: ClusterIssuer
```

ClusterIssuer requires cluster-scoped opt-in.

---

# 41. Argo CD

First-class:

```yaml
argocd:

  applications: {}

  applicationSets: {}
```

Argo CD CRDs should remain mostly native:

```yaml
argocd:

  applications:

    child:

      spec:
        project: default
        source: {}
        destination: {}
        syncPolicy: {}
```

Do not build another abstraction layer over the entire Argo API.

---

# 42. Other operators

Support primarily through:

```yaml
extraObjects:
```

Examples:

* Flux;
* ExternalDNS;
* OpenTelemetry Operator;
* Istio;
* Traefik;
* Crossplane;
* Kyverno;
* Strimzi;
* CloudNativePG;
* VictoriaMetrics Operator;
* custom internal CRDs.

Dedicated support can be introduced later when repetitive patterns justify it.

---

# 43. Root-level shared resources

Resources not logically owned by one app live at root level.

Example:

```yaml
configMaps:

  shared-config:
    data:
      ENVIRONMENT: production


persistentVolumeClaims:

  shared-data:
    size: 100Gi
    accessMode: ReadWriteMany


services:

  shared-service:
    ...


externalSecrets:

  shared-secret:
    ...


networkPolicies:

  shared-policy:
    ...
```

App-local resources and root resources must normalize to the same internal resource representation.

---

# 44. Automatic naming

Default naming:

```text
<release>-<app>
```

Related resources:

```text
<release>-<app>-<resource>
```

Example:

```text
release-api
release-api-main
release-api-metrics
release-api-data
release-api-database
```

Names must be deterministic.

---

# 45. Standard labels

Generated resources should consistently use:

```yaml
app.kubernetes.io/name:
app.kubernetes.io/instance:
app.kubernetes.io/version:
app.kubernetes.io/managed-by: Helm
app.kubernetes.io/component:
app.kubernetes.io/part-of:
```

Selectors must remain stable across upgrades.

---

# 46. Overrides

Every generated app should expose:

```yaml
overrides:

  metadata: {}

  workload: {}

  pod: {}
```

Example:

```yaml
apps:
  api:

    overrides:

      pod:
        enableServiceLinks: false
        setHostnameAsFQDN: true

      workload:
        minReadySeconds: 15
```

This is the main escape hatch for valid Kubernetes fields not modeled explicitly.

---

# 47. Merge semantics

## Maps

Recursive deep merge.

## Scalars

Override replaces base.

## Lists

Replace by default.

Do not implement automatic generic list merging.

Prefer map-based public APIs where practical.

---

# 48. Patches

Release-level advanced mutation:

```yaml
patches:

  - target:
      kind: Deployment
      app: api

    type: merge

    patch:
      spec:
        template:
          metadata:
            annotations:
              example.com/foo: bar
```

Initial implementation:

```text
JSON Merge Patch
```

Optional later:

```text
JSON6902
```

Do not promise Strategic Merge Patch for arbitrary CRDs.

---

# 49. `extraObjects`

Universal raw escape hatch:

```yaml
extraObjects:

  - apiVersion: example.io/v1
    kind: Example

    metadata:
      name: example

    spec:
      foo: bar
```

App-local:

```yaml
apps:
  api:

    extraObjects:

      - apiVersion: example.io/v1
        kind: Example
        ...
```

---

# 50. Docker Compose frontend

Compose support is isolated under:

```yaml
compose:
```

Example:

```yaml
compose:

  services:

    api:

      image: ghcr.io/example/api:1.0

      command:
        - /app/server

      environment:
        LOG_LEVEL: info

      ports:
        - "8080:8080"

      volumes:
        - data:/data

      deploy:
        replicas: 2

  volumes:
    data: {}

  configs: {}

  secrets: {}
```

---

# 51. Compose translation

Conceptual mapping:

| Compose            | Internal / Kubernetes     |
| ------------------ | ------------------------- |
| `services`         | apps/workloads            |
| `image`            | container image           |
| `command`          | args/command              |
| `entrypoint`       | command                   |
| `environment`      | env                       |
| `ports`            | container ports + Service |
| `expose`           | Service ports             |
| `volumes`          | volumes/PVC/mounts        |
| `configs`          | ConfigMap                 |
| `secrets`          | existing Secret reference |
| `healthcheck`      | probe                     |
| `deploy.replicas`  | replicas                  |
| `deploy.resources` | resources                 |

Compose is a frontend only.

Internally:

```text
compose
   ↓
normalization
   ↓
same internal application model
   ↓
same renderers
```

---

# 52. Compose extensions

Chart-specific fields should use valid Compose extension syntax:

```yaml
x-kubernetes:
```

Example:

```yaml
compose:

  services:

    migration:

      image: example/api

      x-kubernetes:
        type: Job

        backoffLimit: 3
```

---

# 53. Unsupported Compose functionality

Initially do not emulate:

```text
depends_on
links
network_mode
ipc
pid
devices
build
extends
profiles
```

Unsupported semantics must fail explicitly or produce clear validation errors.

They must never be silently ignored where behavior could change materially.

---

# 54. Internal architecture

Conceptual rendering pipeline:

```text
values
  │
  ├── apps
  │     ↓
  │  app normalization
  │
  ├── root shared resources
  │     ↓
  │  resource normalization
  │
  └── compose
        ↓
     compose normalization
           │
           ▼
     internal object model
           │
           ▼
       shorthand expansion
           │
           ▼
     reference resolution
           │
           ▼
        renderers
           │
           ▼
        overrides
           │
           ▼
         patches
           │
           ▼
     Kubernetes manifests
```

---

# 55. Internal object model

Templates should not duplicate logic between:

```text
apps.api.services.main
```

and:

```text
services.shared
```

Both should normalize into the same conceptual object.

Example:

```text
Service {
    ownerApp: api | null
    logicalName: main
    resolvedName: release-api-main
    spec: ...
}
```

This applies to:

* Services;
* ConfigMaps;
* PVCs;
* Secrets;
* monitoring resources;
* policies;
* certificates;
* other generated objects.

---

# 56. Template organization

Recommended structure:

```text
templates/
├── _helpers.tpl
├── _validation.tpl
├── _normalize.tpl
├── _references.tpl
├── _merge.tpl
│
├── workloads/
│   ├── deployment.yaml
│   ├── statefulset.yaml
│   ├── daemonset.yaml
│   ├── job.yaml
│   ├── cronjob.yaml
│   └── pod.yaml
│
├── core/
│   ├── services.yaml
│   ├── configmaps.yaml
│   ├── pvc.yaml
│   ├── serviceaccounts.yaml
│   ├── ingress.yaml
│   ├── pdb.yaml
│   └── rbac.yaml
│
├── gateway-api/
│   ├── httproute.yaml
│   ├── grpcroute.yaml
│   ├── tcproute.yaml
│   ├── udproute.yaml
│   └── tlsroute.yaml
│
├── secrets/
│   ├── external-secret.yaml
│   ├── secret-store.yaml
│   └── sealed-secret.yaml
│
├── autoscaling/
│   ├── hpa.yaml
│   └── keda.yaml
│
├── monitoring/
│   ├── servicemonitor.yaml
│   ├── podmonitor.yaml
│   └── prometheusrule.yaml
│
├── policies/
│   ├── networkpolicy.yaml
│   └── cilium.yaml
│
├── cert-manager/
├── argocd/
│
└── extra-objects.yaml
```

---

# 57. Helper architecture

Reusable helpers should render:

```text
names
labels
selectors
annotations
image
container
containers
initContainers
env
envFrom
ports
volumes
mounts
securityContext
resources
references
services
podSpec
metadata
```

Resource templates should remain small orchestration layers.

---

# 58. Values schema

Provide:

```text
values.schema.json
```

Known high-level API should be validated strictly.

Use:

```json
"additionalProperties": false
```

where reasonable.

Generic escape hatches should allow arbitrary Kubernetes structures:

```text
overrides
patch
extraObjects
operator-native spec blocks
```

---

# 59. Validation rules

Must catch at least:

* unsupported workload type;
* CronJob without `schedule`;
* missing image where required;
* simultaneous app-level implicit container fields and `containers`;
* invalid port definitions;
* invalid `ref` references;
* invalid HPA/KEDA combinations;
* invalid PDB combinations;
* unknown secret provider;
* plaintext secret values where prohibited;
* cluster-scoped objects without opt-in;
* malformed Gateway API route configuration;
* conflicting automatic and explicit Service definitions;
* invalid local references.

---

# 60. Security defaults

Recommended global defaults:

```yaml
global:

  containerSecurityContext:

    allowPrivilegeEscalation: false

    capabilities:
      drop:
        - ALL
```

Do not force universally:

```text
readOnlyRootFilesystem
runAsNonRoot
fixed UID/GID
```

because some applications legitimately require exceptions.

---

# 61. Cluster-scoped resources

Creation must require:

```yaml
global:
  allowClusterScopedResources: true
```

Examples:

```text
ClusterRole
ClusterRoleBinding
ClusterSecretStore
ClusterIssuer
CiliumClusterwideNetworkPolicy
PriorityClass
```

Attempting creation without opt-in should fail.

---

# 62. Config checksum rollout

Chart-managed ConfigMaps should optionally trigger workload rollout.

For example:

```text
checksum/config
```

Do not assume that external secret changes automatically trigger Pod rollout.

Integrations with reload controllers can be added later.

---

# 63. Testing requirements

Required:

```text
helm lint
helm template
helm-unittest
kubeconform
```

Recommended:

```text
chart-testing
kind
```

---

# 64. Unit test matrix

Tests must include:

* default Deployment;
* explicit Deployment;
* StatefulSet;
* DaemonSet;
* Job;
* CronJob;
* Pod;
* implicit single container;
* multiple containers;
* init containers;
* scalar port shorthand;
* automatic Service;
* explicit multiple Services;
* mounts;
* PVC shorthand;
* ConfigMap;
* ExternalSecret;
* SealedSecret;
* Ingress;
* HTTPRoute;
* GRPCRoute;
* TCPRoute;
* UDPRoute;
* TLSRoute;
* HPA;
* KEDA;
* PDB;
* ServiceMonitor;
* PodMonitor;
* PrometheusRule;
* NetworkPolicy;
* CiliumNetworkPolicy;
* ServiceAccount;
* RBAC;
* cert-manager;
* Argo CD;
* root shared resources;
* `ref` resolution;
* external `name` resolution;
* overrides;
* patches;
* extraObjects;
* Compose normalization;
* invalid inputs.

---

# 65. Golden tests

Recommended:

```text
tests/golden/
├── minimal-app.yaml
├── web-app.yaml
├── multi-container.yaml
├── stateful.yaml
├── jobs.yaml
├── gateway-api.yaml
├── secrets.yaml
├── monitoring.yaml
├── compose.yaml
└── full-stack.yaml
```

---

# 66. Example files

Provide:

```text
examples/
├── minimal/
├── web-app/
├── multi-container/
├── stateful/
├── job/
├── cronjob/
├── gateway-api/
├── ingress/
├── persistent-storage/
├── external-secrets/
├── sealed-secrets/
├── monitoring/
├── autoscaling/
├── network-policy/
├── compose/
└── full-stack/
```

Every example must render successfully in CI.

---

# 67. Documentation structure

README should cover:

1. philosophy;
2. installation;
3. minimal application;
4. app model;
5. single-container shorthand;
6. multi-container workloads;
7. workloads;
8. ports and Services;
9. volumes and mounts;
10. configs;
11. secrets;
12. Ingress;
13. Gateway API;
14. autoscaling;
15. monitoring;
16. NetworkPolicy;
17. operator integrations;
18. root shared resources;
19. Compose compatibility;
20. `ref` vs `name`;
21. overrides;
22. patches;
23. extraObjects;
24. security;
25. migration/versioning.

---

# 68. API versioning

The values schema is a public API.

Use Semantic Versioning.

```text
PATCH
bug fixes without intentional values API changes

MINOR
new optional features/keys

MAJOR
breaking values API or rendering behavior
```

Deprecated fields should normally survive at least one minor version where practical.

---

# 69. Implementation phases

## Phase 1 — Foundation

Implement:

* chart skeleton;
* `global`;
* `apps`;
* default Deployment;
* all workload types;
* implicit main container;
* explicit containers;
* init containers;
* global inheritance;
* naming;
* labels;
* validation;
* overrides.

---

## Phase 2 — Core resources

Implement:

* ports;
* automatic Service generation;
* explicit Services;
* ConfigMaps/configs;
* PVCs;
* volumes;
* unified mounts;
* ServiceAccounts;
* Ingress;
* PDB;
* RBAC;
* NetworkPolicy.

---

## Phase 3 — References and normalization

Implement:

* `ref`;
* `name`;
* app-local reference resolution;
* root shared reference resolution;
* automatic naming;
* normalized internal objects;
* conflict detection.

---

## Phase 4 — Gateway API

Implement:

* HTTPRoute;
* GRPCRoute;
* TCPRoute;
* UDPRoute;
* TLSRoute;
* existing Gateway references;
* shorthand default backend support.

---

## Phase 5 — Secrets and operators

Implement:

* app-local `secrets`;
* External Secrets Operator;
* SecretStore;
* ClusterSecretStore;
* Sealed Secrets;
* cert-manager;
* cluster-scoped gates.

---

## Phase 6 — Autoscaling and monitoring

Implement:

* HPA;
* KEDA;
* ServiceMonitor;
* PodMonitor;
* PrometheusRule;
* monitoring shorthand.

---

## Phase 7 — Advanced integrations

Implement:

* CiliumNetworkPolicy;
* CiliumClusterwideNetworkPolicy;
* Argo CD Application;
* Argo CD ApplicationSet;
* generic operator support through `extraObjects`.

---

## Phase 8 — Compose frontend

Implement:

* `compose.services`;
* images;
* commands;
* entrypoint;
* environment;
* ports;
* volumes;
* configs;
* secrets;
* healthcheck;
* deploy replicas/resources;
* `x-kubernetes`;
* unsupported-field validation;
* Compose-to-internal normalization.

---

## Phase 9 — Advanced mutation

Implement:

* recursive overrides;
* JSON Merge Patch;
* optional JSON6902;
* app-level extraObjects;
* root-level extraObjects.

---

# 70. Canonical compact example

```yaml
global:

  imageRegistry: ghcr.io

  storageClass: standard

  labels:
    app.kubernetes.io/part-of: platform

  containerSecurityContext:
    allowPrivilegeEscalation: false
    capabilities:
      drop:
        - ALL


apps:

  api:

    replicas: 3

    image: example/api:1.4

    ports:

      http:
        containerPort: 8080
        servicePort: 80

      metrics:
        containerPort: 9090
        servicePort: 9090

    env:

      LOG_LEVEL: info

      DATABASE_PASSWORD:

        secret:
          ref: database
          key: password

    configs:

      application:

        data:

          config.yaml: |
            server:
              listen: ":8080"

    secrets:

      database:

        externalSecret:

          secretStoreRef:
            name: production
            kind: ClusterSecretStore

          data:

            password:

              remoteRef:
                key: production/database
                property: password

    mounts:

      config:

        config:
          ref: application
          key: config.yaml

        path: /etc/app/config.yaml

      data:

        pvc:
          size: 10Gi

        path: /data

    routes:

      http:

        public:

          parentRefs:

            - name: public
              namespace: gateway-system

          hostnames:
            - api.example.com

          port: http

    autoscaling:

      type: HPA

      minReplicas: 3
      maxReplicas: 20

    monitoring:

      metrics:
        port: metrics

    networkPolicy:

      defaultDeny: true
```

This should be sufficient to generate approximately:

```text
Deployment
Service
ConfigMap
ExternalSecret
PVC
HTTPRoute
HPA
ServiceMonitor
NetworkPolicy
```

without requiring the user to repeat selectors, generated names, volume definitions and other Kubernetes boilerplate.

---

# 71. Canonical multi-container example

```yaml
apps:

  api:

    replicas: 3

    containers:

      api:

        image: example/api:1.4

        ports:
          http: 8080

        mounts:

          shared:
            path: /data

      envoy:

        image: envoyproxy/envoy:v1.35

        ports:
          proxy: 10000

        mounts:

          shared:
            path: /data
            readOnly: true

      otel:

        image: otel/opentelemetry-collector:0.135

    initContainers:

      migration:

        image: example/api:1.4

        command:
          - /app/migrate

    volumes:

      shared:
        emptyDir: {}

    services:

      main:

        ports:

          http:
            port: 80
            targetPort: http
```

---

# 72. Explicitly rejected design

Do **not** implement:

```text
app = container
```

and do not automatically merge apps into Pods based on matching workload type.

Reason:

containers in one Pod must share:

* lifecycle;
* replica count;
* scheduling;
* node placement;
* networking namespace;
* scaling;
* workload controller.

Two Deployments having the same `type` does not imply that they belong to the same Pod.

The correct abstraction remains:

```text
apps.<name> = workload / Pod template
```

with:

```text
implicit single container
```

or:

```text
explicit containers map
```

---

# 73. Final design rules

The implementation should preserve these rules:

```text
apps.<name> = one workload / Pod template

Deployment is the default type

single-container workloads require no containers wrapper

multi-container workloads use containers map

common PodSpec fields live directly under app

global contains shared defaults

presence of dictionary key means enabled

ref = logical chart-managed resource

name = literal Kubernetes resource

automatic Service generation is allowed from servicePort

mounts normalize PVC/ConfigMap/Secret/emptyDir into Volume + VolumeMount

app-local configs and secrets provide higher-level abstractions

root resources exist for shared/standalone objects

Compose is an isolated frontend

advanced Kubernetes remains accessible through overrides, patches and extraObjects

no plaintext secrets by default

cluster-scoped resources require explicit permission
```

The primary goal is to make simple deployments very short while ensuring that advanced Kubernetes configurations never require modifying or forking the chart.
