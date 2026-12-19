# Production Deployment

Illustrative configuration patterns for the Universal Helm Chart, covering HPA/PDB rollout topology
and security. The examples live in [`examples/production-deployment/`](../examples/production-deployment/)
and their manifests/assertions are checked by the chart quality gate (`./tests/run-tests.sh`).

This document describes **what the chart renders**. Live cluster installation, upgrade, and rollout are
**not run**. Sample overlays render manifests and pass structural fixture assertions only; no runtime,
cluster installation, rollout, or operational behavior was checked. This example does not guarantee
availability or establish production readiness. Platform behavior (scheduling, disruption, autoscaling)
depends on the target cluster and its CRDs/operators.

Related: [`docs/values.md`](values.md) (merge precedence, list replacement, security contexts), [`docs/resources.md`](resources.md)
(resource inventory), and the security guidance in [UX-020](#ux-020--security) below.

---

## UX-017 — Production Deployment

The sample demonstrates resource requests/limits, selected PodDisruptionBudgets, hardened security
contexts, and monitoring on selected workloads. These settings alone do not establish production
readiness or availability.

### What the chart renders

| Concern | Values path | Rendered kind | Base default |
|---|---|---|---|
| Resource requests/limits | `apps.<app>.resources` | container `resources` | required in base |
| PodDisruptionBudget | `apps.<app>.disruptionBudget` | `PodDisruptionBudget` | Selected workloads only: web, api, worker; none for database/cache |
| Container security context | `global.containerSecurityContext` / `apps.<app>.containerSecurityContext` | container `securityContext` | `allowPrivilegeEscalation: false`, `drop: [ALL]`, `readOnlyRootFilesystem: true`, `runAsNonRoot: true`, `seccompProfile: RuntimeDefault` |
| Monitoring | `apps.<app>.monitoring` | `ServiceMonitor` / `PodMonitor` / `PrometheusRule` | configured for web/api/worker; no database/cache monitor, PostgreSQL exporter, or database PodMonitor |
| HPA | `apps.<app>.autoscaling: {type: HPA}` | `HorizontalPodAutoscaler` | minReplicas 3, maxReplicas 15/20 |

Digest-pinned images are used in the production overlay (`ghcr.io/example/web:1.0.0@sha256:…`) subject to the
chart's supply-chain route: images come from already-available references and digests are pinned at render
time; the chart does not generate plaintext secrets or fetch images at template time.

Example base render snippet (web Deployment, release `demo`):

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-web
  namespace: demo-ns
spec:
  replicas: 3
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 25%
      maxUnavailable: 25%
  progressDeadlineSeconds: 600
  minReadySeconds: 10
  revisionHistoryLimit: 10
  selector:
    matchLabels:
      app.kubernetes.io/name: web
      app.kubernetes.io/instance: demo
  template:
    metadata:
      labels:
        app.kubernetes.io/name: web
        app.kubernetes.io/instance: demo
    spec:
      containers:
      - name: web
        image: ghcr.io/example/web:1.0.0
        resources:
          requests:
            cpu: 250m
            memory: 256Mi
          limits:
            cpu: 1000m
            memory: 1Gi
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop:
            - ALL
          readOnlyRootFilesystem: true
          runAsNonRoot: true
          seccompProfile:
            type: RuntimeDefault
---
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: demo-web-hpa
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: demo-web
  minReplicas: 3
  maxReplicas: 15
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 70
  - type: Resource
    resource:
      name: memory
      target:
        type: Utilization
        averageUtilization: 80
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300
      policies:
      - type: Percent
        value: 10
        periodSeconds: 60
    scaleUp:
      stabilizationWindowSeconds: 0
      policies:
      - type: Percent
        value: 100
        periodSeconds: 15
      - type: Pods
        value: 4
        periodSeconds: 15
      selectPolicy: Max
---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: demo-web-pdb
spec:
  minAvailable: 2
```

### Overlays

Three illustrative environment overlays extend `values-base.yaml`. Web and API are multi-replica Deployments;
database is a one-replica PostgreSQL StatefulSet with one volume claim template and a reference to an
existing Secret; cache is a one-replica Redis Deployment. The database and cache do not have HA topologies.
The overlays render examples only and are not runtime-validated:

| Overlay | Fixture id | Replicas | PDB | NetworkPolicy | HPA bounds | Notes |
|---|---|---|---|---|---|---|
| dev | `examples/production-deployment/dev` | Web/API 1; database/cache 1 | disabled for web/api/worker | defaultDeny: false | workload-specific; see values | Development-oriented sample |
| staging | `examples/production-deployment/staging` | Web/API 2–3; database/cache 1 | web/worker `minAvailable: 1`; api `maxUnavailable: 1`; none for database/cache | defaultDeny: true | workload-specific; see values | Staging sample |
| prod | `examples/production-deployment/prod` | Web/API 5; database/cache 1 | web `minAvailable: 3`; api `maxUnavailable: 1`; worker `minAvailable: 2`; none for database/cache | defaultDeny: true | workload-specific; see values | Production-shaped render sample; not runtime-validated |

Usage:

```bash
# Base (production defaults)
helm template demo . -f examples/production-deployment/values-base.yaml

# Dev overlay
helm template demo . -f examples/production-deployment/values-base.yaml -f examples/production-deployment/values-dev.yaml

# Staging overlay
helm template demo . -f examples/production-deployment/values-base.yaml -f examples/production-deployment/values-staging.yaml

# Production overlay
helm template demo . -f examples/production-deployment/values-base.yaml -f examples/production-deployment/values-prod.yaml
```

List replacement applies to overlays: `resources`, `topologySpreadConstraints`, `networkPolicy.ingress/egress`,
`monitoring.metrics`, and `autoscaling.metrics` are lists and replace the base entirely when set on an overlay.
Maps (`env`, `securityContext`) deep-merge per key.

---

## UX-018 — HA (High Availability)

The sample applies topology spread, pod anti-affinity, and selected PDBs to stateless workloads; it does
not model database or cache high availability. These rendered settings do not guarantee availability.

### Topology spread constraints

`apps.<app>.topologySpreadConstraints` renders into `spec.template.spec.topologySpreadConstraints` for
Deployment, StatefulSet, and DaemonSet workloads. The production sample configures spread constraints on
the multi-replica `api` Deployment. It does not configure HA spread for the single-replica database or cache.

The `whenUnsatisfiable` value controls scheduling behavior: `DoNotSchedule` (hard requirement) for zone
spread in prod/staging where applicable, `ScheduleAnyway` (soft preference) where relaxed.

### Pod anti-affinity

`apps.<app>.affinity.podAntiAffinity` separates replicas across nodes. `api` uses `preferredDuringSchedulingIgnoredDuringExecution`
with weight 100 in base/prod and weight 50 in staging, keyed on `app.kubernetes.io/name` and
`app.kubernetes.io/instance` with `topologyKey: kubernetes.io/hostname`.

### PDB

PDBs are configured only for selected stateless workloads:
- web: `minAvailable: 3` (prod, 5 replicas)
- worker: `minAvailable: 2` (prod, 3 replicas)
- api: `maxUnavailable: 1` (prod, 5 replicas)

There is no database or cache PDB. A PDB constrains some voluntary disruptions; it does not create replicas,
provide failover, or ensure availability. The one-replica PostgreSQL StatefulSet is not an HA database topology.

---

## UX-019 — Rollout

Deployment rollout controls: `maxSurge`, `maxUnavailable`, `progressDeadlineSeconds`, `minReadySeconds`,
and `revisionHistoryLimit`.

### Deployment rollout

`apps.<app>.strategy` (RollingUpdate) with `rollingUpdate.maxSurge` / `rollingUpdate.maxUnavailable`, plus
`progressDeadlineSeconds`, `minReadySeconds`, and `revisionHistoryLimit` are top-level Deployment fields.

Base/prod values for `api`:
- `maxSurge: 25%`, `maxUnavailable: 25%`
- `progressDeadlineSeconds: 600`
- `minReadySeconds: 10`
- `revisionHistoryLimit: 10`

Staging relaxes `revisionHistoryLimit` to 5 and uses `ScheduleAnyway` topology spread. Dev disables PDB and
opens the network policy for rapid iteration.

### Job rollout

`apps.<app>.backoffLimit`, `ttlSecondsAfterFinished`, and `activeDeadlineSeconds` render on Job. The
`migration` Job sets `suspend: true` (not run by default) and a 3600s active deadline.

---

## UX-020 — Security

Security defaults and hardening options. No plaintext secret generation anywhere in the chart.

### Container security context defaults

Container security defaults merge in this order: `global.containerSecurityContext` → `apps.<app>.containerSecurityContext` → `apps.<app>.containers.<name>.securityContext` (last wins). `apps.<app>.securityContext` is Pod-level and is not inherited by containers:

```yaml
global:
  containerSecurityContext:
    allowPrivilegeEscalation: false
    capabilities:
      drop:
        - ALL
    readOnlyRootFilesystem: true
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
```

The migration Job sets `runAsUser: 1000` and `fsGroup: 1000` in its Pod-level `securityContext`; `fsGroup` is not a container field. `readOnlyRootFilesystem` and `runAsNonRoot` are **options, not forced** — unsetting them in an overlay
removes them from that container.

Scheduling selectors in these examples use `app.kubernetes.io/name` without release identity, so they intentionally select matching app Pods across Helm releases. Values files are YAML input and do not evaluate Helm template expressions.

### NetworkPolicy

`apps.<app>.networkPolicy.defaultDeny: true` renders a `NetworkPolicy` with `policyTypes: [Ingress, Egress]`
and empty ingress/egress lists (`[]`), blocking all traffic unless explicit `ingress`/`egress` rules are
declared. Base config declares cross-app rules (`fromApp`/`toApp` shorthand resolving to stable
`app.kubernetes.io/name` + `/instance` selectors).

Dev overlay sets `defaultDeny: false` for configured workloads and emits no policyTypes for them. This is
not a blanket guarantee that the namespace is open: other policies and cluster networking can still apply.
The staging/prod default-deny policies rely on the configured peers and ports. Gateway/Prometheus access
uses the `gateway-system`/`monitoring` namespace-name labels; database access is limited to declared API/
worker paths. Actual reachability requires a NetworkPolicy-enforcing CNI and matching cluster namespaces
and labels, and is not checked by rendering these fixtures.

### No plaintext secrets

Secrets reference `ref` (chart-managed logical resource) or `name` (literal existing name) — never inline
plaintext values. The chart does not generate secrets, tokens, or credentials at render time.

---

## Runtime not run

Live cluster behavior (install, upgrade, rollback, HPA scaling, PDB eviction, NetworkPolicy enforcement)
**was not checked**. The overlays only render manifests and run structural fixture assertions:

- `helm lint` passes for base, dev, staging, and prod fixtures.
- `helm template` renders all manifests without errors.
- Structural assertions in `checks-base.yaml`, `checks-dev.yaml`, `checks-staging.yaml`, and
  `checks-prod.yaml` pass via `./tests/run-tests.sh`.

Platform behavior (actual pod distribution, disruption budgets enforced, HPA metrics scraped, NetworkPolicy
applied) depends on the target cluster, its CNI, metrics server, storage, and operator configuration. The
render checks do not verify runtime behavior, operational readiness, or availability.

---

## Verification

Run the quality gate for this feature:

```bash
./tests/run-tests.sh examples/production-deployment
```

This renders base + each overlay and asserts HPA/PDB/security/rollout fields per fixture. All four fixture
IDs (`base`, `dev`, `staging`, `prod`) are covered.

Negative controls: `disruptionBudget: null` in dev removes the PDB; `defaultDeny: false` emits no
`policyTypes`. These are asserted as `absent` or `policyTypes.@len: 0` in `checks-dev.yaml`.
