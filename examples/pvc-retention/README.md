# Retain a PVC when uninstalling a Helm release

This example renders a chart-created `PersistentVolumeClaim`, annotates it
through the chart's PVC `annotations` values API, and mounts that claim into the
application. It contains no plaintext secrets. The rendered annotation is
`helm.sh/resource-policy: keep`.

Helm's official [resource-policy guidance](https://helm.sh/docs/howto/charts_tips_and_tricks/#tell-helm-not-to-uninstall-a-resource)
states that `keep` leaves the object orphaned when Helm would otherwise delete
it. An orphan is no longer managed as part of the release: do not interpret
this as Helm continuing to upgrade or clean up the PVC. An operator must
inventory the orphaned claim and arrange its later cleanup deliberately.

This annotation does not set or guarantee a PersistentVolume reclaim policy.
The reclaim policy and backing storage behavior remain controlled by the
Kubernetes platform and storage provider. This manifest example does not test
Helm uninstall behavior, workload runtime, or persistence across pod or release
lifecycle events; it only checks rendered YAML. Verify the platform-specific
storage and recovery behavior separately before relying on it for data safety.
