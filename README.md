# Universal Application Helm Chart

[![CI](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/ci.yml/badge.svg)](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/ci.yml)
[![Release](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/release.yml/badge.svg)](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/release.yml)

A single, dependency-free Helm chart for describing and deploying **arbitrary application stacks** on Kubernetes — from one small container to complex multi-component systems — without forking the chart.

- **Helm (client):** `>=3.8.0`
- **Kubernetes (cluster):** `>=1.25.0-0` (chart `kubeVersion` in [`Chart.yaml`](Chart.yaml))
- **License:** Apache-2.0

---

## Quickstart (local checkout + local package — no remote actions)

### 1. Local checkout render (seconds)

```console
# From the repository root (checkout only; examples/ is not in the chart archive)
helm lint . -f examples/deployment/values.yaml
helm template quickstart . -f examples/deployment/values.yaml --namespace quickstart-ns > render.yaml
```

Inspect `render.yaml` — it contains exactly one Deployment `quickstart-web` and its automatic Service `quickstart-web` (official nginx-unprivileged 1.31.11 on container port 8080, exposed by the Service on port 80; 2 replicas, probes, resource limits).

### 2. Local package render (no registry required)

```console
# From the repository root; the version must match Chart.yaml
helm package . --version 1.1.0
helm template quickstart ./universal-app-1.1.0.tgz -f examples/deployment/values.yaml --namespace quickstart-ns > render-package.yaml
```

The checkout and locally packaged chart render the same chart package content with these example values; the smoke test compares their rendered resources. This does not claim that a local `.tgz` is byte-for-byte identical to the OCI artifact published by the release workflow.

For an extracted standalone package or an OCI chart, `examples/` is not included. Supply your own values file instead of using the repository example path, for example `helm template quickstart ./universal-app-1.1.0.tgz -f ./my-values.yaml` or `helm template quickstart oci://ghcr.io/tldr-devops/charts/universal-app --version <version> -f ./my-values.yaml`.

Chart 1.1.0 adds per-kind CRD API version overrides without changing the built-in versions. If your cluster runs Gateway API v1.0.0, use the [compatibility overlay](docs/values.md#crd-api-versions) to select `v1alpha2` for TCPRoute, UDPRoute, and TLSRoute while keeping HTTPRoute at `v1`.

### 3. Install (optional, requires a cluster)

```console
# From the repository root (checkout + included example values)
helm install quickstart . -f examples/deployment/values.yaml --namespace quickstart-ns --create-namespace

# Or from the locally packaged chart, still from the repository root
helm install quickstart ./universal-app-1.1.0.tgz -f examples/deployment/values.yaml --namespace quickstart-ns --create-namespace
```

For an extracted standalone package or OCI chart, install with a separately supplied values file; repository `examples/` values are unavailable outside the checkout.

Verify:

```console
helm status quickstart -n quickstart-ns
kubectl get pods,deployments,services -n quickstart-ns
```

### 4. Automated smoke test (render/package checks only)

```console
./tests/quickstart-smoke.sh           # runs local + local-package render + structural comparison
./tests/quickstart-smoke.sh local     # local checkout render only
./tests/quickstart-smoke.sh package   # locally packaged chart render only
```

The script performs local checkout/package `helm lint` and `helm template`, archive policy checks, structural assertions, and render parity. It does not run `helm install` or contact a cluster. **Kind runtime install is a separate check and has not been locally verified.**

The script:
- Renders `examples/deployment/values.yaml` from the local checkout and from the locally packaged chart (`helm package --version 1.1.0`)
- Verifies each render produces exactly one Deployment and one Service with correct deterministic names
- Confirms the two render products are structurally identical (ignoring Helm metadata timestamps)

No remote registry actions are performed. These checks do not establish Kubernetes runtime install behavior; kind runtime install is separate and not locally verified.

---

## Prerequisites: Chart vs Platform

Nothing below the first group is installed by this chart. The chart declares no subchart dependencies and ships no `crds/` directory; it only renders the objects you enable in values.

### Chart / Client Side (needed to render or install)

| Requirement | Notes |
|---|---|
| Helm `>=3.8.0` | For local renders a checkout or extracted chart directory; for OCI, a Helm 3.x registry client (`helm registry login`). |
| Your values file(s) | The chart defaults render no workloads (`apps: {}`); presence of keys enables resources. |
| Registry access (OCI installs only) | Network access to `ghcr.io`, and pull rights if the package is private. |
| Image pull access | Every `image:` you reference must be pullable by the cluster; attach pull secrets (`global.imagePullSecrets` or app-level) for private images. |

### Cluster / Platform Side (pre-installed by the platform, only for features you enable)

| Feature you enable | Platform prerequisite | If it is missing |
|---|---|---|
| Any workload | Kubernetes `>=1.25.0-0`, a target namespace, and RBAC allowing your identity to create/update the kinds you enable | Install/API errors at apply time; Helm still renders. |
| PVCs from shorthand, `mounts.pvc.size`, or `volumeClaimTemplates` | A default StorageClass, or the `storageClass` you name (a provisioner must back it). `global.storageClass: "-"` disables defaulting ([`docs/values.md`](docs/values.md)). | PVCs stay `Pending`. |
| `routes:` (Gateway API, opt-in) | Gateway API CRDs covering every kind you use ([`docs/resources.md`](docs/resources.md) §2), plus a pre-created `GatewayClass` and `Gateway`; the chart creates neither. | Routes render but are not `Accepted`, or the API server rejects them if the CRDs are absent. |
| ExternalSecrets, SealedSecrets, cert-manager, KEDA, Prometheus Operator, Cilium, Argo CD objects | The corresponding CRDs and operator/controller for that feature only ([`docs/resources.md`](docs/resources.md) §§3–9). | Objects render but nothing reconciles them (or apply fails without the CRD). |
| Cluster-scoped kinds (`ClusterRole`, `ClusterIssuer`, `ClusterSecretStore`, …) | `global.allowClusterScopedResources: true` **and** cluster-level RBAC for your identity | Rendering fails with an explicit message until the opt-in is set ([`docs/values.md`](docs/values.md)). |

For development of the chart itself (not needed to install it), the test gate additionally needs `bash`, `python3`, and PyYAML for `tests/checks.py`.

---

## Model, Values & Security

- `apps.<name>` describes one Kubernetes workload/Pod template (Deployment by default), not one container. Supported kinds: Deployment, StatefulSet, DaemonSet, Job, CronJob and Pod.
- Named resources are enabled by presence; there are no `enabled:` flags. `ref` resolves a chart-managed resource, while `name` refers to a literal existing resource.
- Workload names are deterministic (`<release>-<app>`); related resources use `<release>-<app>-<resource>`. Selectors use stable name/instance labels.
- Helm maps merge, but lists replace wholesale. Chart inheritance and field-level details are in the [values reference](docs/values.md).
- The chart does not generate plaintext Secrets. Cluster-scoped resources require `global.allowClusterScopedResources: true` and appropriate cluster RBAC. Container defaults include `allowPrivilegeEscalation: false` and dropped capabilities.

## Capabilities

The chart covers six workload kinds, containers and services, configuration and operator-backed secrets, persistent storage, Gateway API routes, autoscaling, monitoring, policy, RBAC, mutation (`overrides`, `patches`, `extraObjects`) and a Compose-compatible frontend. Detailed values, limitations, and examples are maintained in the linked references below; unsupported Compose semantics are rejected rather than silently ignored.

## Examples & Evidence

[`examples/`](examples/) contains installable examples and render-only fixtures. `./tests/run-tests.sh` exercises the examples; the [`example catalog`](examples/README.md) describes them. Render/API checks do not prove runtime readiness or controller behavior; those require a target cluster and its platform prerequisites.

## Documentation

| Document | Contents |
|---|---|
| [`docs/registry.md`](docs/registry.md) | GHCR OCI chart location, public/private pulls, and safe authentication |
| [`docs/values.md`](docs/values.md) | Values, merge precedence, list replacement, and resource configuration |
| [`docs/configuration.md`](docs/configuration.md) | Configuration patterns and recipes |
| [`docs/storage.md`](docs/storage.md) | PVCs, claim templates, mounts, volumes, and storage classes |
| [`docs/networking.md`](docs/networking.md) | Gateway API and networking patterns |
| [`docs/compose.md`](docs/compose.md) | Compose frontend contract and limitations |
| [`docs/resources.md`](docs/resources.md) | Renderable Kubernetes APIs/CRDs and validation coverage |
| [`docs/production.md`](docs/production.md) | Production deployment considerations |
| [`docs/gitops.md`](docs/gitops.md) | GitOps usage |
| [`docs/troubleshooting.md`](docs/troubleshooting.md) | Symptom-oriented diagnosis |
| [`docs/limitations.md`](docs/limitations.md) | Platform dependencies, behavior boundaries, and guarantees |
| [`docs/upgrades.md`](docs/upgrades.md) | Versioning, preflight, staged upgrades, and rollback limits |
| [`docs/migrations.md`](docs/migrations.md) | Migration guidance |
| [`docs/environments.md`](docs/environments.md) | Environment and overlay patterns |
| [`docs/ide.md`](docs/ide.md) | IDE support |

## Development & Release

Run `./tests/run-tests.sh` for the chart quality gate; `./tests/quickstart-smoke.sh` checks checkout and packaged renders. CI also performs API dry-run checks; neither check establishes runtime behavior. Releases are tag-driven: `Chart.yaml` version must match the `vX.Y.Z` tag. The release workflow tests, packages, and publishes the versioned OCI chart.

## License

Apache-2.0 — see [`LICENSE`](LICENSE).
