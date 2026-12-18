# Limitations and guarantees

This page sets the boundary between chart-rendered configuration and behavior supplied by Helm, Kubernetes, applications, and platform controllers. The chart renders Kubernetes objects from values; it does not operate a cluster or guarantee that rendered objects are accepted, scheduled, reconciled, or healthy.

## Platform dependencies

- `Chart.yaml` declares Kubernetes `>=1.25.0-0`, but that constraint does not prove that a target cluster serves every API or field in a selected configuration. Check the target cluster and the [resource inventory](resources.md).
- The chart packages no CRDs and installs no controllers/operators. External Secrets, Sealed Secrets, cert-manager, KEDA, Prometheus Operator, Cilium and Argo CD objects require compatible CRDs; reconciliation features also require the corresponding controller/operator. Gateway API use additionally requires its CRDs, a controller, and pre-existing `GatewayClass`/`Gateway` resources. Missing APIs may cause apply errors; absent controllers may leave custom resources unreconciled.
- The chart does not create StorageClasses, provisioners, PVs, or network plugins. PVC binding and lifecycle depend on the cluster's StorageClass and CSI driver. See [storage lifecycle](storage.md).
- Kubernetes `NetworkPolicy` enforcement depends on a CNI that implements it. Cilium-specific policy objects additionally require the matching Cilium CRDs and control plane. Rendering a policy does not prove traffic is restricted.

## Rendered intent is not runtime behavior

Helm lint/template and manifest/API validation check only the properties described by their respective gates; they do not prove application startup, readiness, successful scheduling, routing, policy enforcement, autoscaling, monitoring, or operator reconciliation on your cluster. The repository's limited nginx lifecycle smoke is not a general application or controller guarantee (see [validation boundaries](resources.md#11-kubernetesapi-validation-boundaries)).

There is **no scale or performance benchmark** for this chart, and **no runtime, availability, latency, throughput, capacity, or scale guarantee**. Results depend on the application, images, workload shape, cluster, node resources, networking, storage, and controller configuration. Measure and validate those properties in an environment representative of your deployment before relying on them.

## Compose fidelity

The `compose:` values frontend is a constrained migration aid, not a Docker Compose runtime or complete Compose implementation. Supported fields are normalized into Kubernetes resources; unsupported semantics are rejected or unavailable rather than emulated. For example, Compose startup ordering (`depends_on`) has no equivalent here, and named-volume behavior maps to PVCs with platform-dependent storage. See the [Compose contract and differences](compose.md).

## Storage and secret boundaries

- The chart renders PVC claims and references; it does not back up, restore, retain, or migrate application data. Uninstall removes release-tracked PVC objects; the storage platform's reclaim policy determines what happens to backing storage. A Helm rollback changes Kubernetes release manifests, not data. Back up and rehearse restore procedures before changes; see [storage lifecycle](storage.md).
- The chart does not generate plaintext Kubernetes Secrets or credentials. Secret references identify existing or operator-managed resources; they do not provision secret providers or guarantee delivery. Protect values files, rendered manifests, and cluster access according to your security practices.

## Autoscaling

HPA rendering requires the Kubernetes autoscaling API and suitable metrics (commonly supplied by metrics-server for resource metrics). HPA output alone does not provide metrics or guarantee a scale decision. KEDA rendering requires compatible KEDA CRDs and a running KEDA operator; triggers also depend on their external metric sources. Neither mechanism guarantees capacity, response time, or successful scheduling. See [resource inventory](resources.md) and [production guidance](production.md).

## Gateway API

The chart renders Routes only; it does not install Gateway API CRDs, a controller, `GatewayClass`, or `Gateway`. CRD channel/version availability, listener attachment, cross-namespace policy, backend reachability, and route acceptance depend on the target platform/controller. Check route status and controller conditions after applying. The chart's render-time validation is not a route acceptance guarantee; see [networking](networking.md) and [resource inventory](resources.md#2-gateway-api-crd-installed-separately--opt-in).

## Validation source of truth

The rendered manifests and chart schema are authoritative for chart output. The [resource inventory](resources.md#10-validation--schema-tooling-what-the-current-gate-actually-does) describes what local and CI checks cover and their limits. Re-run checks against the exact chart version, values, and target API/platform before rollout; no check described here substitutes for target-environment validation.
