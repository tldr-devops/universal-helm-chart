# Environment overlays

Use Helm values files to configure the **same logical app** differently per release or environment. This page describes values composition and dependencies; it does not deploy anything or guarantee that a target cluster accepts a rendered resource.

## Compose the same app progressively

Keep shared settings in a base file, then pass one environment overlay after it. Helm merges maps recursively, replaces scalars, and replaces lists as whole values. Therefore an overlay that changes a list must include the complete list intended for that environment. See the [values merge reference](values.md#merge-precedence-and-list-replacement) for both Helm coalescing and the chart's separate `global` → app/container inheritance rules.

The [same-app-overlays example](../examples/same-app-overlays/) provides base, dev, staging, and prod values plus assertions. For example, render production from the repository root:

```sh
helm template demo . \
  -f examples/same-app-overlays/values-base.yaml \
  -f examples/same-app-overlays/values-prod.yaml
```

The example's stable `apps.web` identity keeps generated names and stable selector labels consistent, while the production overlay changes replicas, environment labels and values, resource requests/limits, route parent/hostnames, and adds HPA configuration. Environment overlays do not create isolated environments by themselves: choose the release name and target namespace for each installation/upgrade, and review the rendered manifests before applying.

To check the executable example assertions, run the chart test gate:

```sh
./tests/run-tests.sh
```

The values files are inputs to rendering; the harness's production assertion set is `examples/same-app-overlays/checks-prod.yaml`.

## Distinguish dependency types

- **Chart packaging dependencies:** `Chart.yaml` currently declares no Helm chart dependencies. Do not run `helm dependency update` as a prerequisite for the overlay example.
- **Rendered-resource/API dependencies:** built-in Kubernetes resources need an API server that serves their API versions. The chart declares `kubeVersion: ">=1.25.0-0"`; this is a Helm compatibility constraint, not a check that a particular cluster has every optional API or feature enabled.
- **Optional CRD/controller dependencies:** defining a CRD-backed resource (for example Gateway API Routes, External Secrets, cert-manager, or KEDA) requires the relevant CRD to be installed in the target cluster and, where the resource needs reconciliation, its controller. Those platform components are not installed by this chart. Consult the [resource inventory](resources.md) and the platform's installed versions before opting in.
- **Workload/runtime relationships:** this chart creates Kubernetes objects but does not orchestrate application readiness dependencies. The Compose frontend explicitly rejects `depends_on`; represent runtime dependency behavior in the application/platform rather than assuming Compose ordering is carried into Kubernetes.

Rendering with `helm template` is offline and does not check cluster availability, installed CRDs, controller health, Gateway acceptance, image availability, or workload readiness. For a CRD-backed feature, verify target-cluster API availability and platform policy separately. A chart render or the repository's API validation jobs are not proof that the target cluster is compatible with every currently published CRD/controller version.

## Check the effective configuration

Inspect the final manifest for each release/environment, especially list-valued fields, route parent references, resource requests, and cluster-scoped resources. Values-file order matters: a later `-f` overrides an earlier scalar and can replace a complete list. The chart-level inheritance layer applies only to fields implemented by the templates; see the [values reference](values.md#layer-2--the-chart-inherits-global--app--containerresource).

For deployment, select the intended release and namespace explicitly, use the team's established upgrade/value-retention procedure, and review the diff before applying. This guide intentionally does not prescribe a production rollout policy or claim that environment-specific settings are safe for a particular cluster.
