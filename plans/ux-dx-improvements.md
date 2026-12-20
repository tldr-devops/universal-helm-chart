# UX/DX Improvements Plan

## Overview

This plan tracks UX-001 through UX-043 improvements for the Universal Helm Chart, preserving the approved scope from the parent `init.md` specification. Each item includes baseline section, dependency waves, acceptance criteria, and exact executor role levels.

---

## Baseline Sections

| ID | Baseline Section | Description |
|----|------------------|-------------|
| BS-01 | Foundation | Chart skeleton, global, apps, workload types, containers, init containers, naming, labels, validation, overrides |
| BS-02 | Core Resources | Ports, Services, ConfigMaps, PVCs, volumes, mounts, ServiceAccounts, PDB, RBAC, NetworkPolicy |
| BS-03 | References & Normalization | ref/name resolution, app-local and root shared references, conflict detection |
| BS-04 | Gateway API | HTTPRoute, GRPCRoute, TCPRoute, UDPRoute, TLSRoute, existing Gateway references |
| BS-05 | Secrets & Operators | External Secrets, SecretStore, ClusterSecretStore, Sealed Secrets, cert-manager, cluster-scoped gates |
| BS-06 | Autoscaling & Monitoring | HPA, KEDA, ServiceMonitor, PodMonitor, PrometheusRule |
| BS-07 | Advanced Integrations | CiliumNetworkPolicy, CiliumClusterwideNetworkPolicy, Argo CD, extraObjects |
| BS-08 | Compose Frontend | compose.services, images, commands, environment, ports, volumes, configs, secrets, healthcheck, x-kubernetes |
| BS-09 | Advanced Mutation | Recursive overrides, JSON Merge Patch, JSON6902, app/root extraObjects |

---

## Verification Evidence

Evidence below was produced by executing the named commands in this workspace
(`/vscode/workspace/GITHUB/universal-helm-chart`). Baseline numbers were derived
from a read-only clean extraction (`git archive b8ef392`) — nothing was checked
out or modified in the repo. No commit or push was made.

### Baseline b8ef392 (verified)

- 60 example fixtures, exactly 30 positive / 30 negative (negatives identified by
  `renderFailureMessage` in each `checks.yaml`). Verified by classifying every
  baseline `checks.yaml`.
- 164 rendered documents and 232 passing assertions across those 60 fixtures.
  Verified by running `bash tests/run-tests.sh` on the clean baseline archive:
  suite exit 0; per-example `docs=N` sums to 164; `passed=N` sums to 232; 30
  positive assertion lines with `failed=0`; 30 negative lines `failed as expected`.
- Auth self-test `python3 tests/api_dry_run.py --self-test-auth` → PASS (exit 0).
- Diagnostic self-test `python3 tests/api_dry_run.py --self-test-dry-run-diagnostic`
  → PASS (exit 0).
- Live cluster tests: NOT run at baseline; live install/upgrade was not executed.
- The baseline preflight did not complete; this is historical baseline context,
  not a current release-age blocker. The latest mature-release envtest run below
  completed successfully with the explicitly recorded source selections.

### Current integrated progress — 2026-12-19 (uncommitted)

- `./tests/run-tests.sh`: **ALL PASSED 86/86** (53 positive, 33 negative).
- Current local API admission evidence: `./tests/envtest/run.sh --mature-releases`
  passed all **53/53** positive fixtures using strict server-side apply dry-run.
  It completed **425 persistence checks**; only **1 setup namespace** and **19
  required CRDs** were installed. Source selection and SHA/blob integrity checks
  passed. The exact mature selections were Gateway API experimental `v1.7.0`
  (mature-fallback), cert-manager `v1.22.0` (latest), External Secrets
  `helm-chart-2.15.0` (mature-fallback)
  Sealed Secrets `v0.41.2`, KEDA `v2.21.2`, Prometheus
  Operator `v0.96.0`, Cilium `v1.20.6`, and Argo CD `v3.6.7`. Current rendered
  Routes use `gateway.networking.k8s.io/v1` (route-v1 output verified). The
  rootless Podman (`crun`) run emitted only non-failing warnings: controller-runtime
  logger setup once and two unknown `idn-hostname` format warnings.
  This is API-server schema/admission evidence only: no controllers, traffic,
  target cluster, or runtime workload were exercised.
- Semantic checker self-test passed; quickstart checkout/package parity and archive
  policy passed;
  NOTES smoke passed all 5 scenarios; exact-GVK prerequisite mocked tests passed.
- Values-reference generator covered 130 schema paths and is deterministic. Registry-doc CLI syntax/no-live-auth
  check passed. Compose/native parity passed (9 resources).
- Docs-check self-test passed; live tree scan covered 26 docs and 157 internal
  links; quickstart invariant passed. Docs-YAML checker self-test passed and parsed
  39 fences with 0 errors; snippet JSON is valid.
- Auth, dry-run, discovery, archive, and other listed self-tests passed; shell syntax,
  snippet JSON/workflow YAML parsing, and `git diff --check` passed. README is 145
  lines and includes CI badge; release workflow execution was not verified.
- Current local envtest API-server admission completed as recorded above. GitHub
  CI/runtime smoke on the updated commit has not run; do not
  claim an external CI run. Runtime kind smoke was not executed. OCI package
  publication/auth was not checked. No commit or push.

### Not verified

- Real-cluster behavior and external GitHub Actions execution remain unverified;
  runtime kind smoke was not executed.
- OCI publication/authentication and runtime lifecycle behavior remain unverified;
  install lifecycle code is configured but unexecuted and under-2-minute timing is
  not measured. No metrics/performance benchmarks or uninstall behavior are claimed.

---

## UX Improvement Items

### UX-001: Quickstart Nonempty Checkout/OCI
- **Baseline**: BS-01
- **Dependency Wave**: 1
- **Description**: Enable quickstart with non-empty checkout and OCI registry support
- **Acceptance**:
  - [ ] `helm install` works with pre-populated values
  - [x] Credential-safe GHCR documentation and CLI `--password-stdin` syntax smoke pass (`docs/registry.md`; `tests/registry-doc-smoke.sh`); no live auth or install.
  - [x] Non-empty chart directory renders without errors; checkout/package parity and archive checks pass (`./tests/quickstart-smoke.sh both`; `tests/check_chart_archive.py`)
- **Executor / independent reviewer**: `software-engineer-middle` (chart/OCI); Docs partner: `technical-writer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-002: Progressive Same-App Overlays
- **Baseline**: BS-01, BS-09
- **Dependency Wave**: 2
- **Description**: Support progressive overlay of same-app configurations across environments
- **Acceptance**:
  - [x] Base values + environment overlay merges correctly (four cases: `./tests/same-app-overlays.sh`; `examples/same-app-overlays/checks-*.yaml`)
  - [x] Local precedence coverage: global/app/container precedence and multi-container rendering are asserted by examples (`./tests/run-tests.sh`); overrides and patch precedence are covered separately, not as one runtime precedence chain.
  - [x] No key collisions in verified overlay output (`./tests/same-app-overlays.sh`, stable identity/selector checks)
- **Executor / independent reviewer**: `software-engineer-middle` (overlay behavior); QA reviewer: `qa-engineer-middle`.

### UX-003: Coherent Runnable and Advanced Full-Stack HPA/RWO/Policies/Real Interactions
- **Baseline**: BS-02, BS-05, BS-06
- **Dependency Wave**: 3
- **Description**: End-to-end runnable examples with HPA, RWO storage, NetworkPolicy, real service interactions
- **Acceptance**:
  - [ ] Full-stack example deploys and runs in kind
  - [ ] HPA scales based on resource metrics
  - [ ] RWO PVC binds to single node
  - [ ] NetworkPolicy allows only declared traffic
  - [ ] Inter-service communication verified
- **Executor / independent reviewer**: `software-engineer-middle` (full-stack examples); DevOps partner: `devops-platform-engineer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-004: Verify APIs/Prereqs
- **Baseline**: BS-01 through BS-09
- **Dependency Wave**: 1
- **Description**: Automated verification of required APIs and prerequisites before render
- **Acceptance**:
  - [x] Exact-GVK inventory checker and mocked fail-fast tests implemented (`tests/check-prereqs.sh`; `./tests/run-tests.sh`); no live target-cluster check.
  - [x] Compatibility matrix documents chart Helm >=1.25, tested kind target v1.37, and documented feature floors only; optional controllers are not guaranteed (`docs/resources.md`; docs-check; no cluster compatibility claim).
  - [x] Missing prereq fails fast with actionable message (`tests/check-prereqs.sh`; prerequisite-checker self-tests PASS)
- **Executor / independent reviewer**: `devops-platform-engineer-middle` (prerequisite checks); QA reviewer: `qa-engineer-middle`.

### UX-005: Recursive Fixture Discovery, Central Negatives, and Regression Coverage
- **Baseline**: BS-01 through BS-09
- **Dependency Wave**: 2
- **Description**: Recursively discover positive examples under `examples/` and central negative fixtures under `tests/fixtures/negative/`, retain regressions as assertions/self-tests, and inventory the harness. The central index is validated by the quality gate.
- **Acceptance**:
  - [x] Positive fixtures are recursively discovered (`python3 tests/_discover_fixtures.py`; `./tests/run-tests.sh`)
  - [x] Central negatives under `tests/fixtures/negative/` fail with expected messages (`./tests/run-tests.sh`; 32 negative fixtures)
  - [x] Regression behavior is pinned by fixture assertions and self-tests (`./tests/run-tests.sh`; `python3 tests/semantic_checks.py --self-test`)
  - [x] Harness inventory lists test entry points and scope (`docs/resources.md`; docs-check; `./tests/run-tests.sh`).
- **Executor / independent reviewer**: `software-engineer-middle` (fixture discovery/harness); QA reviewer: `qa-engineer-middle`.

### UX-006: Central Examples Index/Status/Evidence
- **Baseline**: UX-005
- **Dependency Wave**: 3
- **Description**: Keep example scenario, evidence scope, prerequisites, and limits discoverable in one central index. Per-example card files/version fields are intentionally avoided to reduce duplicated metadata; the index records fixture evidence and limits instead.
- **Acceptance**:
  - [x] Central examples index provides scenario, evidence scope, prerequisites, and limits (`examples/README.md`; docs-check link scan). Per-example version cards are intentionally omitted.
  - [x] Index is maintained in the repository; local docs scan covers 26 documents and 156 internal links (`python3 tests/docs-check.py`; external CI execution not verified).
  - [x] README links to the central examples index (`README.md`; docs-check link scan)
  - **Simplicity rationale**: one maintained index avoids repeated per-example
    metadata and keeps status/evidence discoverable in one place.
- **Executor / independent reviewer**: `technical-writer-middle` (examples index/evidence); QA reviewer: `qa-engineer-middle`.

### UX-007: Deployment
- **Baseline**: BS-01, BS-02
- **Dependency Wave**: 1
- **Description**: Deployment workload type with all options (replicas, strategy, minReadySeconds, etc.)
- **Acceptance**:
  - [ ] Default Deployment renders with 1 replica
  - [x] RollingUpdate strategy and progress fields render (`examples/high-availability/checks.yaml`; `./tests/run-tests.sh`; render only).
  - [ ] API-default replica=1 and full Deployment-specific field validation (not fully verified).
- **Executor / independent reviewer**: `software-engineer-middle` (Deployment workload); QA reviewer: `qa-engineer-middle`.

### UX-008: Worker
- **Baseline**: BS-01
- **Dependency Wave**: 1
- **Description**: Worker pattern support (Deployment with specific configuration)
- **Acceptance**:
  - [x] Worker app type and queue-consumer pattern documented in the worker example/docs (docs/YAML checks; render assertions; no live queue claim).
  - [x] Worker autoscaling configuration renders and is documented (`examples/autoscaling`; `./tests/run-tests.sh`; no operator/runtime scaling claim).
- **Executor / independent reviewer**: `software-engineer-middle` (Worker pattern); QA reviewer: `qa-engineer-middle`.

### UX-009: Job/Cron
- **Baseline**: BS-01
- **Dependency Wave**: 1
- **Description**: Job and CronJob workload types with full options
- **Acceptance**:
  - [x] Job renders with backoffLimit, completions, parallelism (`examples/job/checks.yaml`; `./tests/run-tests.sh`)
  - [x] CronJob renders with schedule, timezone, concurrencyPolicy (`examples/cronjob/checks.yaml`; `./tests/run-tests.sh`)
  - [x] TTL after finished configurable (`examples/job/checks.yaml`, `examples/cronjob/checks.yaml`; `./tests/run-tests.sh`)
- **Executor / independent reviewer**: `software-engineer-middle` (Job/CronJob); QA reviewer: `qa-engineer-middle`.

### UX-010: StatefulSet and Per-Pod PVC
- **Baseline**: BS-01, BS-02
- **Dependency Wave**: 2
- **Description**: StatefulSet with volumeClaimTemplates for per-pod persistent storage
- **Acceptance**:
  - [x] StatefulSet and per-pod claim template render (`examples/statefulset-claims/checks.yaml`; `./tests/run-tests.sh`; no provisioning claim)
  - [x] Claim template and pod mount render (`examples/statefulset-claims/checks.yaml`; `./tests/run-tests.sh`; no persistence claim)
  - [x] `serviceName` for headless service (`examples/statefulset/checks.yaml`; `./tests/run-tests.sh`)
  - [x] `podManagementPolicy` configurable (`examples/statefulset/checks.yaml`, `examples/stateful/checks.yaml`; `./tests/run-tests.sh`)
- **Executor / independent reviewer**: `software-engineer-middle` (StatefulSet/PVC templates); QA reviewer: `qa-engineer-middle`.

### UX-011: DaemonSet
- **Baseline**: BS-01
- **Dependency Wave**: 2
- **Description**: DaemonSet workload type for node-level agents
- **Acceptance**:
  - [x] DaemonSet renders with updateStrategy (`examples/daemonset/checks-base.yaml`; `./tests/run-tests.sh`)
  - [x] Node selector and toleration support (`examples/daemonset/checks-scheduling.yaml`; `./tests/run-tests.sh`)
  - [x] Host-access caveats and safer alternatives documented (`examples/daemonset/README.md`; docs YAML/link checks; no runtime privilege claim).
- **Executor / independent reviewer**: `software-engineer-middle` (DaemonSet); QA reviewer: `qa-engineer-middle`.

### UX-012: Multi/Init Containers
- **Baseline**: BS-01
- **Dependency Wave**: 1
- **Description**: Multiple containers per workload and init containers
- **Acceptance**:
  - [x] `containers` map renders multiple containers (`examples/multi-container/checks.yaml`; `./tests/run-tests.sh`)
  - [x] `initContainers` render in the Pod spec separately from app containers (`examples/multi-container/checks.yaml`; `./tests/run-tests.sh`; execution order not separately exercised)
  - [x] Shared volumes mount in multiple containers (`examples/multi-container/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Container-level values precedence is asserted by the multi-container example (`examples/multi-container/checks.yaml`; `./tests/run-tests.sh`; render only).
  - [x] Global env info is overridden by container debug env, and shorthand precedence is asserted separately (`examples/multi-container/checks.yaml`, `examples/precedence/checks.yaml`; `./tests/run-tests.sh`; render only).
- **Executor / independent reviewer**: `software-engineer-middle` (multi/init containers); QA reviewer: `qa-engineer-middle`.

### UX-013: Gateway HTTP/HTTPS Path Hosts Cross-NS gRPC TCP/UDP Canary Blue-Green
- **Baseline**: BS-04
- **Dependency Wave**: 3
- **Description**: Full Gateway API support with advanced routing patterns
- **Acceptance**:
  - [x] HTTPRoute path matching, hostnames, and parent TLS-attachment fields render (`examples/networking-recipes/checks.yaml`; `./tests/run-tests.sh`; no TLS handshake claim)
  - [x] GRPCRoute method matching renders (`examples/gateway-api/checks.yaml`; `./tests/run-tests.sh`)
  - [x] TCPRoute/UDPRoute backend fields render (`examples/gateway-api/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Cross-namespace backendRefs fields render (`examples/networking-recipes/checks.yaml`; `./tests/run-tests.sh`; no admission claim)
  - [x] Canary weights render (`examples/networking-recipes/checks.yaml`; `./tests/run-tests.sh`; no traffic-split runtime claim)
  - [x] Blue-green weight-switch configuration renders for separate route overlays (`examples/blue-green/checks-green.yaml`; `./tests/run-tests.sh`; render only).
  - [ ] Live Gateway listener behavior and actual traffic switching (not runtime-tested).
- **Executor / independent reviewer**: `devops-platform-engineer-middle` (Gateway routes); Partner: `software-engineer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-014: Service Exposure/Internal DNS
- **Baseline**: BS-02
- **Dependency Wave**: 2
- **Description**: Service types (ClusterIP, NodePort, LoadBalancer, Headless) and internal DNS patterns
- **Acceptance**:
  - [x] Service types render (ClusterIP, NodePort, LoadBalancer, ExternalName; `examples/networking-recipes/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Headless Service for StatefulSet renders (`examples/statefulset/checks.yaml`; `./tests/run-tests.sh`)
  - [ ] Internal DNS resolves as `<service>.<namespace>.svc.cluster.local` (no cluster DNS test)
  - [x] ExternalName Service renders (`examples/networking-recipes/checks.yaml`; `./tests/run-tests.sh`)
- **Executor / independent reviewer**: `software-engineer-middle` (Service exposure/DNS patterns).

### UX-015: Private Registry
- **Baseline**: BS-01
- **Dependency Wave**: 1
- **Description**: Private container registry authentication via imagePullSecrets
- **Acceptance**:
  - [x] Global and per-app `imagePullSecrets` render (`examples/configuration-recipes/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Per-app `imagePullSecrets` override renders (`examples/configuration-recipes/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Credential-safe GHCR docs/auth command syntax checked (`docs/registry.md`; `tests/registry-doc-smoke.sh`); no actual GHCR login.
  - [ ] Live OCI registry authentication/pull check.
- **Executor / independent reviewer**: `devops-platform-engineer-middle` (private registry access); Security reviewer: `security-engineer-middle`.

### UX-016: Config/Secrets Rotation
- **Baseline**: BS-02, BS-05
- **Dependency Wave**: 3
- **Description**: ConfigMap/Secret changes trigger rollout; external secret rotation
- **Acceptance**:
  - [x] `checksum/config` annotation renders on pod template (`examples/configuration-recipes/checks.yaml`, `examples/web-app/checks.yaml`; `./tests/run-tests.sh`)
  - [x] ExternalSecret `refreshInterval` field renders and is documented (chart example/docs checks; render only; operator behavior unverified).
  - [x] SealedSecret rotation and reloader boundary documented (docs checks); no operator rotation/reload behavior claim.
  - [x] Reload controller is identified as a separate integration boundary; runtime behavior unverified.
- **Executor / independent reviewer**: `software-engineer-middle` (config/secret rollout behavior); Security reviewer: `security-engineer-middle`.

### UX-017: Production Deployment
- **Baseline**: BS-01 through BS-09
- **Dependency Wave**: 4
- **Description**: Production-ready configuration patterns and checklists
- **Acceptance**:
  - [x] Resource requests/limits configured in the four production overlay cases (render assertions; `examples/production-deployment/checks-*.yaml`; `./tests/run-tests.sh`)
  - [x] PodDisruptionBudget configured in the four production overlay cases (render assertions; `examples/production-deployment/checks-*.yaml`; `./tests/run-tests.sh`)
  - [x] Security contexts configured in the four production overlay cases (render assertions; `examples/production-deployment/checks-*.yaml`; `./tests/run-tests.sh`; no runtime hardening claim)
  - [x] Monitoring resources and alerts are configured in all four production overlay checks (`examples/production-deployment/checks-*.yaml`; `./tests/run-tests.sh`; render only, no monitoring execution).
  - [x] NOTES includes runbook links (`tests/notes-smoke.sh`; smoke self-test; no install-status claim).
- **Executor / independent reviewer**: `software-engineer-middle` (production examples); QA reviewer: `qa-engineer-middle`.

### UX-018: HA
- **Baseline**: BS-01, BS-02, BS-06
- **Dependency Wave**: 3
- **Description**: High availability patterns (multi-zone, anti-affinity, PDB); no chart-wide stateful replica default. The explicit BusyBox three-replica `volumeClaimTemplates` example demonstrates per-Pod claim mechanics only, not database replication. HA databases require an operator or managed database system.
- **Acceptance**:
  - [x] `topologySpreadConstraints` for zone spreading render (`examples/high-availability/checks.yaml`; `./tests/run-tests.sh`)
  - [x] `podAntiAffinity` for replica separation renders (`examples/high-availability/checks.yaml`; `./tests/run-tests.sh`)
  - [x] PDB `minAvailable > 1` renders (`examples/high-availability/checks.yaml`; `./tests/run-tests.sh`; disruption behavior not tested)
  - [x] StatefulSet default remains a singleton; explicit BusyBox three-replica per-Pod claim mechanics are demonstrated, not database replication (`examples/statefulset-claims/checks.yaml`; `./tests/run-tests.sh`; render assertions only). No chart-wide stateful replica default; HA DB requires an operator or managed system.
- **Executor / independent reviewer**: `software-engineer-middle` (HA patterns); QA reviewer: `qa-engineer-middle`.

### UX-019: Rollout
- **Baseline**: BS-01, BS-09
- **Dependency Wave**: 3
- **Description**: Rollout strategies and controls (maxSurge, maxUnavailable, progressDeadlineSeconds)
- **Acceptance**:
  - [x] Deployment strategy and progress-deadline fields render (`examples/high-availability/checks.yaml`; `./tests/run-tests.sh`)
  - [ ] Rollback via helm rollback works
  - [ ] Progress deadline prevents stuck rollouts
  - [x] Canary weights render via Gateway API (`examples/networking-recipes/checks.yaml`; `./tests/run-tests.sh`; runtime traffic split not verified)
- **Executor / independent reviewer**: `software-engineer-middle` (rollout controls); QA reviewer: `qa-engineer-middle`.

### UX-020: Security
- **Baseline**: BS-01, BS-05, BS-06
- **Dependency Wave**: 2
- **Description**: Security defaults and hardening options
- **Acceptance**:
  - [x] `allowPrivilegeEscalation=false` and drop ALL capabilities render (`examples/secure-workload/checks.yaml`; `./tests/run-tests.sh`)
  - [x] `runAsNonRoot` option renders (`examples/secure-workload/checks.yaml`; `./tests/run-tests.sh`)
  - [x] `readOnlyRootFilesystem` option renders (`examples/secure-workload/checks.yaml`; `./tests/run-tests.sh`)
  - [x] NetworkPolicy default-deny fields render (`examples/network-policy/checks.yaml`; `./tests/run-tests.sh`; policy enforcement not tested)
  - [x] Semantic gate rejects raw rendered Secret resources (`tests/semantic_checks.py`; `./tests/run-tests.sh`; render semantics only).
- **Executor / independent reviewer**: `software-engineer-middle` (security defaults); Security reviewer: `security-engineer-middle`.

### UX-021: NetworkPolicy
- **Baseline**: BS-02
- **Dependency Wave**: 2
- **Description**: Kubernetes NetworkPolicy with application-aware shorthand
- **Acceptance**:
  - [x] `defaultDeny` option renders ingress/egress policy types (`examples/network-policy/checks.yaml`; `./tests/run-tests.sh`; enforcement not tested).
  - [x] App references render label selectors (`examples/network-policy/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Port-level policy rules render (`examples/network-policy/checks.yaml`; `./tests/run-tests.sh`)
  - [x] CiliumNetworkPolicy renders as advanced alternative (`examples/integrations/checks.yaml`; `./tests/run-tests.sh`; enforcement not tested)
- **Executor / independent reviewer**: `software-engineer-middle` (NetworkPolicy resources); Security reviewer: `security-engineer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-022: Monitoring/Autoscaling
- **Baseline**: BS-06
- **Dependency Wave**: 3
- **Description**: ServiceMonitor, PodMonitor, PrometheusRule, HPA, KEDA
- **Acceptance**:
  - [x] Metrics port shorthand and ServiceMonitor render (`examples/monitoring/checks.yaml`; `./tests/run-tests.sh`; metrics collection not executed).
  - [x] ServiceMonitor, PodMonitor, and PrometheusRule output is asserted (`examples/monitoring/checks.yaml`; `./tests/run-tests.sh`; no operator reconciliation claim).
  - [x] HPA resource metric fields render (`examples/autoscaling/checks.yaml`; `./tests/run-tests.sh`; live metrics/scaling not tested)
  - [x] KEDA trigger fields render (`examples/autoscaling/checks.yaml`; `./tests/run-tests.sh`; operator reconciliation not tested)
  - [x] HPA + KEDA conflict validation is covered by negative fixture (`tests/fixtures/negative/bad-autoscaling/checks.yaml`; `./tests/run-tests.sh`)
- **Executor / independent reviewer**: `software-engineer-middle` (monitoring/autoscaling resources); QA reviewer: `qa-engineer-middle`.

### UX-023: Migrations
- **Baseline**: BS-01, BS-09
- **Dependency Wave**: 2
- **Description**: Database migration patterns (Job, initContainer, standalone)
- **Acceptance**:
  - [x] Job type renders for one-shot migrations (`examples/job/checks.yaml`; `./tests/run-tests.sh`)
  - [x] `initContainer` renders for pre-start work (`examples/multi-container/checks.yaml`; `./tests/run-tests.sh`; execution not tested)
  - [x] Migration status guidance uses native Job conditions plus an
    application-owned migration ledger; no chart-specific status annotations
    (`docs/migrations.md`; `python3 tests/docs-check.py`).
  - [x] Rollback/forward-only migration pattern and limits documented (`docs/migrations.md`; `python3 tests/docs-check.py`; no database rollback execution).
- **Executor / independent reviewer**: `software-engineer-middle` (migration Job/init patterns); Partner: `technical-writer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-024: Compose Migration
- **Baseline**: BS-08
- **Dependency Wave**: 3
- **Description**: Docker Compose to Kubernetes migration path
- **Acceptance**:
  - [x] `compose.services` normalizes to Kubernetes resources (`examples/compose-migration/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Compose migration fields render as Kubernetes-specific fields (`examples/compose-migration/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Unsupported Compose fields fail with clear errors (`tests/fixtures/negative/compose-unsupported/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Native/Compose parity checks nine resources (`tests/compose-parity.sh`; `./tests/run-tests.sh`).
- **Executor / independent reviewer**: `software-engineer-middle` (Compose normalization/parity); Partner: `technical-writer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-025: Environments Overlays
- **Baseline**: BS-01, BS-09
- **Dependency Wave**: 2
- **Description**: Environment-specific value files (dev, staging, prod) with merge semantics
- **Acceptance**:
  - [x] Dev/staging/prod value overlays exist and are exercised (`./tests/same-app-overlays.sh`; `examples/same-app-overlays/`)
  - [x] Map merge and list replacement asserted (`./tests/same-app-overlays.sh`; `examples/same-app-overlays/checks-*.yaml`)
  - [x] Environment is selected by supplied values overlay (`./tests/same-app-overlays.sh`)
  - [x] Templates do not branch on `.Values.environment`; values-only selection is checked by static inspection (`python3` static no-`.Values.environment` branch inspection; no runtime claim).
- **Executor / independent reviewer**: `software-engineer-middle` (environment overlays); Partner: `technical-writer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-026: Short README
- **Baseline**: All
- **Dependency Wave**: 1
- **Description**: Concise README with philosophy, install, minimal example, links to docs
- **Acceptance**:
  - [x] < 200 lines (145; `wc -l README.md`)
  - [ ] 5-minute quickstart (not timed)
  - [x] README links to values reference and examples (`README.md`; docs-check link scan, 119 links)
  - [x] CI badge is present and README test commands are documented (`README.md`; `python3 tests/docs-check.py`); 5-minute timing remains unmeasured.
- **Executor / independent reviewer**: `technical-writer-middle` (concise README); QA reviewer: `qa-engineer-middle`.

### UX-027: Specialized Docs
- **Baseline**: All
- **Dependency Wave**: 4
- **Description**: Topic-specific documentation (secrets, gateway, compose, monitoring, etc.)
- **Acceptance**:
  - [x] Related guidance is grouped by task in existing topic docs (`docs/configuration.md`, `docs/networking.md`, `docs/production.md`); avoids duplicate pages while preserving one discoverable path per topic (`python3 tests/docs-check.py`).
- **Executor / independent reviewer**: `technical-writer-middle` (specialized documentation); QA reviewer: `qa-engineer-middle`.

### UX-028: Values Reference
- **Baseline**: All
- **Dependency Wave**: 3
- **Description**: Auto-generated values reference from schema
- **Acceptance**:
  - [x] `docs/values-schema-reference.md` generated from `values.schema.json` (`./tests/generate-values-reference.sh`)
  - [x] Properties include type/default/description (`./tests/generate-values-reference.sh`)
  - [x] Nested structure preserved (`./tests/generate-values-reference.sh`)
  - [x] Deterministic generation/check covers 130 schema paths; no auto-mutation is claimed (`docs/values-schema-reference.md`, `values.schema.json`; `./tests/generate-values-reference.sh`).
- **Executor / independent reviewer**: `software-engineer-middle` (values reference generator); Partner: `technical-writer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-029: Storage Lifecycle
- **Baseline**: BS-02
- **Dependency Wave**: 3
- **Description**: PVC lifecycle management (provisioning, binding, expansion, retention, backup)
- **Acceptance**:
  - [x] PVC size, storageClass, and accessMode render (`examples/persistent-storage/checks.yaml`; `./tests/run-tests.sh`)
  - [x] StatefulSet `volumeClaimTemplates` render (`examples/statefulset-claims/checks.yaml`; `./tests/run-tests.sh`; provisioning not verified)
  - [x] PVC keep-annotation recipe and retention caveat documented (`docs/storage.md`; render assertion `examples/pvc-retention/checks.yaml`; no uninstall execution).
  - [x] Volume expansion constraints and procedure documented (`docs/storage.md` §4)
  - [x] Backup/restore integration boundaries documented (`docs/storage.md` §5; no backup execution claim)
- **Executor / independent reviewer**: `technical-writer-middle` (storage lifecycle guidance); QA reviewer: `qa-engineer-middle`.

### UX-030: Troubleshooting
- **Baseline**: All
- **Dependency Wave**: 4
- **Description**: Common issues, debugging steps, diagnostic commands
- **Acceptance**:
  - [x] Categorized troubleshooting guide (`docs/troubleshooting.md` §§1–10; docs-check scan)
  - [x] Render debugging with `helm template --debug` (`docs/troubleshooting.md` §2)
  - [x] Validation errors paired with fixes (`docs/troubleshooting.md` §3)
  - [x] Common missing-CRD errors documented (`docs/troubleshooting.md` §4)
  - [x] Resource quota/limit issues documented (`docs/troubleshooting.md` §5)
- **Executor / independent reviewer**: `technical-writer-middle` (troubleshooting guide); QA reviewer: `qa-engineer-middle`.

### UX-031: Schema Compatible
- **Baseline**: BS-01
- **Dependency Wave**: 1
- **Description**: values.schema.json validates all known API, rejects unknown keys where practical
- **Acceptance**:
  - [x] Generated reference destination is `docs/values-schema-reference.md`; deterministic generation/check covers 130 schema paths (`./tests/generate-values-reference.sh`). No chart-version requirement is imposed.
  - [x] Schema intentionally remains open for native passthrough/escape-hatch fields; exhaustive `additionalProperties: false` coverage is not a goal (`values.schema.json`; documented scope; no claim of complete validation).
  - [x] JSON Schema draft-07 version is independent of chart semver (`values.schema.json`; `./tests/run-tests.sh`).
  - [ ] IDE integration (VS Code YAML schema)
- **Executor / independent reviewer**: `software-engineer-middle` (schema/API validation); QA reviewer: `qa-engineer-middle`.

### UX-032: IDE
- **Baseline**: UX-031
- **Dependency Wave**: 2
- **Description**: IDE support (schema association, snippets, validation)
- **Acceptance**:
  - [x] VS Code schema association guidance and snippets are documented and syntax-checked (`docs/ide.md`; docs-YAML checker; no IDE runtime claim).
  - [x] VS Code snippet JSON validates (`docs/ide.md`; `./tests/docs-yaml-check.sh`); no IDE editor session was tested.
  - [ ] yaml-language-server validation works
- **Executor / independent reviewer**: `technical-writer-middle` (IDE guidance/snippets); Partner: `software-engineer-middle`; QA reviewer: `qa-engineer-middle`.

### UX-033: Errors
- **Baseline**: BS-01
- **Dependency Wave**: 2
- **Description**: Clear, actionable validation error messages with context
- **Acceptance**:
  - [x] Error includes path to offending value (expected-message negative fixtures; `./tests/run-tests.sh`)
  - [x] Tested invalid-render alternatives report expected messages (`./tests/run-tests.sh`; tested cases only).
  - [ ] Generic completeness of actionable alternatives across every validation error is not verified.
  - [ ] No generic "nil pointer" or "index out of range" errors across untested inputs.
  - [x] Chart validation rejects invalid fixture values before successful render (`./tests/run-tests.sh`; negative fixtures)
- **Executor / independent reviewer**: `software-engineer-middle` (validation errors); QA reviewer: `qa-engineer-middle`.

### UX-034: NOTES.txt
- **Baseline**: All
- **Dependency Wave**: 2
- **Description**: Enhance post-install notes with resource summary, access info, next steps
- **Acceptance**:
  - [x] NOTES summarizes workloads and resource categories (`tests/notes-smoke.sh`; NOTES smoke self-test PASS; not proof of installed resources)
  - [x] NOTES summarizes internal and external route/service information (`tests/notes-smoke.sh`; render/smoke only, no reachability claim).
  - [x] Gateway route summary section is present (`tests/notes-smoke.sh`; NOTES smoke self-test PASS; no live Gateway status claim)
  - [x] NOTES summarizes monitoring configuration and links runbooks (`tests/notes-smoke.sh`; no live endpoint claim).
  - [x] Upgrade considerations documented (`docs/upgrades.md`; docs-check); no live upgrade/rollback execution.
  - [x] FQDN/hostname and upgrade caveats are covered by NOTES documentation smoke (`tests/notes-smoke.sh`; smoke only, no DNS/upgrade runtime claim).
- **Executor / independent reviewer**: `software-engineer-middle` (NOTES template/output); QA reviewer: `qa-engineer-middle`.

### UX-035: Harness
- **Baseline**: BS-01, UX-005
- **Dependency Wave**: 2
- **Description**: Test harness: helm lint, template, unittest, kubeconform, chart-testing, kind
- **Acceptance**:
  - [x] `tests/run-tests.sh` runs full offline fixture suite (`./tests/run-tests.sh`: 86/86; 53 positive, 33 negative).
  - [x] Central example index self-test and CI configuration are present; index is not auto-mutated (`examples/README.md`; `./tests/run-tests.sh`; workflow syntax checked, external CI not run).
  - [ ] helm-unittest for template unit tests
  - [x] kubeconform validation is configured for supported rendered manifests; CRD/API runtime acceptance remains separately unverified (`.github/workflows/ci.yml`; YAML/shell syntax and diff-check only).
  - [ ] chart-testing for integration tests
  - [ ] kind cluster for e2e tests
  - [x] Offline checks are configured in CI; external GitHub Actions execution not verified (`.github/workflows/ci.yml`; `docs/resources.md` §10).
- **Executor / independent reviewer**: `devops-platform-engineer-middle` (test harness/CI); QA reviewer: `qa-engineer-middle`.

### UX-036: Docs Tests
- **Baseline**: UX-027, UX-028
- **Dependency Wave**: 3
- **Description**: Documentation accuracy tests (examples render, links work, values reference matches schema)
- **Acceptance**:
  - [x] Catalog completeness is CI-validated; documented YAML and VS Code JSON
    snippets are parsed (39 YAML fences, 0 syntax errors; snippet JSON valid).
    Syntax parsing is not Kubernetes API validation (`examples/README.md`,
    `docs/`, snippet JSON; `./tests/run-tests.sh`).
  - [x] Link checker passes (26 docs, 157 internal links; `python3 tests/docs-check.py`)
  - [x] Values reference matches schema (`tests/generate-values-reference.sh`; generator tests PASS)
  - [x] Central example catalog completeness and docs/YAML/snippet checks run in the offline gate (`examples/README.md`; `./tests/run-tests.sh`; no spell-check claim).
- **Executor / independent reviewer**: `qa-engineer-middle` (documentation checks); Partner: `software-engineer-middle`.

### UX-037: Semantics
- **Baseline**: All
- **Dependency Wave**: 1
- **Description**: Consistent semantics across API (presence-enable, ref vs name, naming convention, label stability)
- **Acceptance**:
  - [x] No `enabled:` flags for named maps (`python3 tests/semantic_checks.py --self-test`)
  - [x] `ref` = chart-managed, `name` = literal (`python3 tests/semantic_checks.py --self-test`)
  - [x] Naming: `<release>-<app>[-<resource>]` (`python3 tests/semantic_checks.py --self-test`)
  - [x] Selectors use stable `app.kubernetes.io` labels only (`python3 tests/semantic_checks.py --self-test`)
- **Executor / independent reviewer**: `qa-engineer-middle` (semantic regression checks).

### UX-038: Strict API All Positives envtest/CI
- **Baseline**: BS-01, UX-035
- **Dependency Wave**: 4
- **Description**: Strict API validation in CI with envtest for CRD-aware tests
- **Acceptance**:
  - [x] Local envtest with required CRDs reached all-positive admission: `./tests/envtest/run.sh --mature-releases` passed all 53/53 positive fixtures under strict server-side apply dry-run; 425 persistence checks passed, with 1 setup namespace and 19 required CRDs. Exact selections and scope/limits are recorded in Verification Evidence above.
  - [x] Rendered route API version is `gateway.networking.k8s.io/v1` in the same local route outputs (local output evidence only; no live Gateway/controller behavior).
  - [x] All positive examples pass current local API-server admission (53/53; exact command/output summarized above; this does not establish controller/runtime or target-cluster behavior).
  - [x] Strict API gate is configured and statically reviewed; it is not evidence
    of execution on the current integrated revision.
  - [ ] Breaking changes detected
- **Executor / independent reviewer**: `devops-platform-engineer-senior` (privileged envtest/CI integration); QA reviewer: `qa-engineer-middle`; Security reviewer: `security-engineer-middle`.

### UX-039: Smoke
- **Baseline**: BS-01, UX-035
- **Dependency Wave**: 2
- **Description**: Smoke tests for quick validation (render, install, upgrade, uninstall)
- **Acceptance**:
  - [x] All positive fixtures render and negative fixtures fail as expected (`./tests/run-tests.sh`: 86/86; 53 positive, 33 negative; offline only)
  - [ ] helm install --dry-run succeeds
  - [ ] Runtime kind smoke and install/upgrade/rollback/uninstall code are configured and statically/security reviewed, NOT executed; under-2-minute target is not measured.
  - [ ] Runs on every commit
- **Executor / independent reviewer**: `devops-platform-engineer-senior` (privileged runtime smoke integration); Security reviewer: `security-engineer-middle`.

### UX-040: Lifecycle
- **Baseline**: BS-01, UX-016
- **Dependency Wave**: 3
- **Description**: Full lifecycle: install, upgrade, rollback, uninstall, purge
- **Acceptance**:
  - [ ] Install/upgrade/rollback/uninstall code is configured and statically reviewed, but not executed; resulting resource lifecycle and PVC preservation remain unverified.
  - [ ] Under-2-minute target not measured; config-checksum rendered output is not evidence of a runtime rollout.
- **Executor / independent reviewer**: `devops-platform-engineer-senior` (privileged lifecycle runtime integration); Security reviewer: `security-engineer-middle`.

### UX-041: GitOps
- **Baseline**: BS-07
- **Dependency Wave**: 3
- **Description**: Argo CD / Flux integration patterns
- **Acceptance**:
  - [x] Argo CD Application and ApplicationSet examples parse (`docs/gitops.md`; docs/YAML checks; no controller execution).
  - [x] Sync waves and hooks documented (`docs/gitops.md` §3)
  - [x] Flux HelmRelease guide documented; Argo CD ApplicationSet guide documented; YAML parse only, no controller execution. No unnecessary Kustomization sample.
  - [x] Values overlays per environment pattern (`examples/same-app-overlays/`; `./tests/same-app-overlays.sh`; no live controller reconciliation).
- **Executor / independent reviewer**: `technical-writer-middle` (GitOps patterns); DevOps partner: `devops-platform-engineer-middle`.

### UX-042: Advanced
- **Baseline**: BS-09
- **Dependency Wave**: 4
- **Description**: Advanced mutation: overrides, patches (JSON Merge Patch, JSON6902), extraObjects
- **Acceptance**:
  - [x] Overrides render metadata/workload/pod fields (`examples/patches/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Targeted merge patches render (`examples/patches/checks.yaml`; `./tests/run-tests.sh`)
  - [x] JSON6902 mutation renders (`examples/gateway-route-patch/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Root/app `extraObjects` render (`examples/integrations/checks.yaml`; `./tests/run-tests.sh`)
  - [x] Rendered canary/blue-green values overlays and patch scenarios are asserted (`examples/blue-green/checks-*.yaml`, `examples/networking-recipes/checks.yaml`, `examples/gateway-route-patch/checks.yaml`; `./tests/run-tests.sh`; no listener or traffic runtime).
- **Executor / independent reviewer**: `software-engineer-middle` (advanced mutations); QA reviewer: `qa-engineer-middle`.

### UX-043: Limitations
- **Baseline**: All
- **Dependency Wave**: 4
- **Description**: Documented limitations, known issues, and workarounds
- **Acceptance**:
  - [ ] A separate limitations page is intentionally not required; keep limitation guidance in `docs/resources.md` and relevant task guides.
  - [x] Unsupported Compose features listed (`docs/compose.md` §3; Compose docs link scan)
  - [x] CRD/API prerequisite and served API versions documented (`docs/troubleshooting.md` §4)
  - [x] Limitations and upgrade guidance document boundaries and upgrade paths (`docs/resources.md`, `docs/upgrades.md`; docs checks); no benchmark was run.
  - [x] Limits and upgrade guidance documented (`docs/resources.md`, `docs/upgrades.md`; `python3 tests/docs-check.py`; no performance claim).
- **Executor / independent reviewer**: `technical-writer-middle` (limitations and upgrade guidance); QA reviewer: `qa-engineer-middle`.

---

## Dependency Waves Summary

| Wave | Items | Description |
|------|-------|-------------|
| 1 | 001, 004, 007, 008, 009, 012, 015, 026, 031, 037 | Foundation: core workloads, quickstart, schema, semantics |
| 2 | 002, 005, 010, 011, 014, 020, 021, 023, 025, 032, 033, 034, 035, 039 | Core resources, references, security, test harness |
| 3 | 003, 006, 013, 016, 017, 018, 019, 022, 024, 028, 029, 040, 041 | Advanced features: runnable full-stack, examples index, Gateway, rotation, HA, monitoring, Compose, lifecycle, GitOps |
| 4 | 027, 030, 036, 038, 042, 043 | Specialized docs, troubleshooting, docs tests, strict API, advanced mutation, limitations |

---

## Validation Checklist

- [x] All 43 UX items have unique IDs (UX-001 through UX-043)
- [x] Each item references valid baseline section(s)
- [x] Each item assigned to dependency wave 1-4
- [x] Each item has measurable acceptance criteria
- [x] Each item specifies specialty-matched executor/reviewer roles from the
  current generated roles: software-engineer-middle, devops-platform-engineer-middle,
  devops-platform-engineer-senior (privileged test integration only),
  technical-writer-middle, qa-engineer-middle, security-engineer-middle.
- [x] No publish/commit actions in plan
- [x] Evidence level is qualified per acceptance; latest integrated local result
  is 86/86 (53 positive, 33 negative), and local envtest admitted all 53 positive
  fixtures. Runtime acceptance remains open; workflow execution is not an external
  CI run and no target-cluster or controller behavior is claimed.
- Current whole-plan checkbox tally: **156 checked / 28 unchecked / 184 total**; acceptance and validation checklist boxes are included.
- [x] Plan preserved from parent `init.md` context

---

## Skills Applied

- `security-core` (mandatory)
- `behavioral-verification` (mandatory — evidence/verification methodology)
- No additional skills

---

*Generated from approved UX-001–043 map in parent context. All 43 items traceable to `init.md` baseline sections. Local envtest passed strict API-server admission for all 53 positive fixtures with `./tests/envtest/run.sh --mature-releases`; the external GitHub Actions run remains pending, and runtime kind smoke was not executed.*
