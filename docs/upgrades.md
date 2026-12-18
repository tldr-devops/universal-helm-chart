# Chart upgrades and rollback

This guide covers preparing an upgrade of a Helm release using this chart. A successful render or Helm rollback does not guarantee application compatibility or recovery of persistent data, CRDs, or controller state.

## Chart version and application version

These are separate version identities:

- **Chart version** (`Chart.yaml: version`) identifies the chart package: templates, schema, and chart defaults. Releases use a `vX.Y.Z` Git tag matching this version; the release workflow checks that match.
- **Application version** (`Chart.yaml: appVersion`) is chart metadata describing an application version. It is not a global image selector and does not automatically change the `image:` values for workloads. Set and review each workload image explicitly; prefer immutable digests where appropriate.

The repository's release mechanism requires chart-version/tag agreement. For consumers, use an explicit chart version and record the actual image versions/digests in the deployment's values or source of truth.

## Compatibility policy

Use Semantic Versioning for chart releases, expressed as `MAJOR.MINOR.PATCH`:

- A **patch** release should contain backward-compatible fixes without intentionally changing the documented values contract or rendered behavior incompatibly.
- A **minor** release may add backward-compatible values or features; existing documented configurations should continue to work.
- A **major** release may introduce incompatible values, template, or rendered-resource changes. Publish migration notes naming affected inputs/outputs and a path to the replacement.

Treat this as a consumer-facing compatibility policy, not a promise that every upstream Kubernetes API, CRD, controller, or application version is compatible. Check each release's migration notes and platform prerequisites. Do not infer safety from a chart version change alone.

## Preflight and staged rollout

1. **Identify the change.** Compare chart versions, release notes, values/schema changes, and rendered resources. Confirm the target Kubernetes version, CRDs, served API versions, controllers/operators, permissions, and storage/network prerequisites for the features in use.
2. **Preserve the release inputs.** Save the current chart version, values files and their ordering, release name/namespace, image references, and the active deployment source of truth (Helm or GitOps). Protect values files that may contain sensitive configuration.
3. **Render the candidate.** Use the exact candidate chart and intended values/overlays to run `helm lint` and `helm template`; inspect the diff against the current release manifest. Check for removed/renamed resources, immutable-field changes, selector/name changes, CRD-backed objects, and accidental removal caused by omitted values. Helm list values replace rather than merge; see [values reference](values.md).
4. **Back up and rehearse data recovery.** Back up application data and relevant external state using platform/application procedures. Verify that restoration is possible in a non-production environment. PVC object backups alone do not prove that application data is recoverable.
5. **Stage before production.** Apply the candidate to a representative staging environment with compatible APIs/controllers and representative configuration/data. Verify workload readiness, application behavior, routes, policies, autoscaling/metrics, and operator status as applicable. A render-only check cannot establish these outcomes.
6. **Roll out deliberately.** Use the established release mechanism and monitor its status and application health. Keep the prior chart/values and a recovery plan available; do not assume that a successful Helm operation means the application or its data is healthy.

Example client-side preflight (replace paths and chart reference with the intended candidate):

```console
helm lint ./candidate-chart -f values.yaml
helm template my-release ./candidate-chart --namespace my-namespace -f values.yaml > candidate.yaml
helm get manifest my-release --namespace my-namespace > current.yaml
```

Inspect the generated manifests securely: rendered output can contain configuration that should not be published or logged. For OCI or packaged charts, use the same pinned chart version intended for deployment and a separately maintained values file.

## PVCs and application data

Chart rollback restores a prior release's Kubernetes manifests; it does not reverse database migrations, restore PVC contents, or recover a deleted backing volume. PVC retention and reclaim behavior are controlled partly by Helm resource lifecycle and partly by the StorageClass/platform. Changing a bound claim's immutable storage settings may require a deliberate data migration to a new claim. Review [storage lifecycle](storage.md), back up before changes, and verify restore procedures independently.

## Rollback limits

`helm rollback` can restore a previous Helm revision's manifests, but it is not an atomic rollback of the full system:

- Application writes made after the prior revision remain unless separately restored or migrated.
- Database/schema changes, external services, and operator side effects are outside the Helm release revision.
- CRDs and custom resources may be managed independently of an ordinary chart release; this chart does not package CRDs. Do not assume a rollback removes, downgrades, or restores CRDs or their data safely.
- Kubernetes may reject rollback updates to immutable fields, or an older manifest may be incompatible with the current API server, CRD, controller, or data schema.
- Workloads may not become ready merely because the previous manifests were submitted.

Before rollback, identify the failure and assess data/schema compatibility. Prefer a tested forward fix when reverting manifests would put old application code against newer data or APIs. Use a separately verified backup/restore or application migration procedure when data recovery is required. Do not promise or assume atomic rollback of data or CRDs.

## Breaking-change migration notes

For every breaking chart release, consult its release notes and migrate values and rendered resources explicitly. In particular, account for removed values, renamed resources, changed selectors/names, altered API versions, changed defaults, list replacement, and any change to how existing PVCs or secrets are referenced. Render old and migrated values against both chart versions when feasible; compare the manifests and test the migration in staging before production. A prior chart version is not a substitute for a migration plan or data backup.

Related: [limitations and guarantees](limitations.md), [resource inventory and validation coverage](resources.md), [storage lifecycle](storage.md), and [GitOps upgrade behavior](gitops.md).
