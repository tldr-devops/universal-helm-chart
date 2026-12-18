# Storage Lifecycle

Persistent volume claim (PVC) lifecycle for the Universal Helm Chart: provisioning, binding, retention, expansion, and backup/restore integration notes.

This document describes **what the chart renders**. The chart creates `PersistentVolumeClaim` objects only; it does **not** create `PersistentVolume` objects, `StorageClass` objects, or any provisioner. Binding, expansion, and reclaim behavior depend on the platform's StorageClass and CSI driver. Claims below describe chart behavior only; platform behavior is documented without guarantees.

Related: [`docs/values.md`](values.md) ("Storage" and reference conventions), [`docs/resources.md`](resources.md) §1 (`PersistentVolumeClaim`).

---

## 1. What the chart creates

A PVC exists when you enable it in values — presence enables, absence disables. There is no `enabled:` flag.

Three ways to create a chart-managed PVC:

| Source | Values path | Claim name |
|---|---|---|
| Root shared claim | `persistentVolumeClaims.<name>` | `<release>-<name>` |
| App-local claim | `apps.<app>.persistentVolumeClaims.<name>` | `<release>-<app>-<name>` |
| Implicit claim from a mount | `apps.<app>.mounts.<name>.pvc: {size: …}` | `<release>-<app>-<mountName>` |

StatefulSet per-pod claims come from `apps.<app>.volumeClaimTemplates.<name>` — Kubernetes names those `<release>-<app>-<templateName>-<ordinal>` at bind time; the chart renders the template only.

Claim names are deterministic across upgrades because selectors use stable labels only (`app.kubernetes.io/name` + `/instance`) and never change.

Example render (from [`examples/persistent-storage/values.yaml`](../examples/persistent-storage/values.yaml), release `demo-storage`, namespace `apps`):

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: demo-storage-logs
  namespace: apps
spec:
  accessModes:
  - ReadWriteMany
  resources:
    requests:
      storage: 20Gi
  storageClassName: standard
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: demo-storage-cache-dump
  namespace: apps
spec:
  accessModes:
  - ReadWriteOnce
  resources:
    requests:
      storage: 5Gi
  storageClassName: standard
```

And the StatefulSet template portion:

```yaml
spec:
  volumeClaimTemplates:
  - metadata:
      name: data
    spec:
      accessModes:
      - ReadWriteOnce
      resources:
        requests:
          storage: 50Gi
      storageClassName: standard
```

---

## 2. PVC creation shorthand

Root or app-local claim config keys:

| Key | Type | Default | Meaning |
|---|---|---|---|
| `size` | string | **required** | `spec.resources.requests.storage`, e.g. `5Gi`, `20Gi` |
| `storageClass` | string | `global.storageClass` | `spec.storageClassName`; `"-"` disables defaulting (no `storageClassName` set) |
| `accessMode` / `accessModes` | string or list | `ReadWriteOnce` | `spec.accessModes`; `accessMode` scalar is normalized to a single-entry list |
| `volumeMode` | string | unset | `spec.volumeMode` (`Filesystem` / `Block`) |
| `selector` | map | unset | `spec.selector` (label selector for an existing PV) |
| `dataSource` / `dataSourceRef` | map | unset | `spec.dataSource` / `spec.dataSourceRef` (clone/snapshot provisioning) |
| `overrides.spec` | map | unset | deep-merged onto the built spec last (escape hatch) |
| `annotations` | map | `{}` | merged onto `metadata.annotations` with global annotations |

`size` is required for any creation shorthand (root claim, app-local claim, or mount `pvc.size`). A mount shorthand without `size` does **not** register a claim; the rendered mount will reference a claim name the chart never creates, producing a dangling reference at apply time.

`storageClass: "-"` disables class defaulting so the cluster's default StorageClass (or none) applies. Omitting `storageClass` entirely inherits `global.storageClass`; when `global.storageClass` is empty, no `storageClassName` is emitted.

Example:

```yaml
persistentVolumeClaims:
  logs:
    size: 20Gi
    accessMode: ReadWriteMany
    storageClass: fast

apps:
  cache:
    image: redis:7
    persistentVolumeClaims:
      dump:
        size: 5Gi
        accessModes: [ReadWriteOnce]
    mounts:
      dump:
        path: /dump
        pvc:
          ref: dump
      ephemeral:
        path: /scratch
        pvc:
          size: 2Gi               # implicit claim <release>-cache-ephemeral
          accessMode: ReadWriteMany
```

`ref` resolves a chart-managed claim (`apps.<app>.persistentVolumeClaims.<key>`, falling back to root `persistentVolumeClaims.<key>`); `name` is a literal pre-existing claim and the chart creates nothing for it. See [`docs/values.md`](values.md) "Reference conventions".

### Name conflicts

An implicit mount claim whose key collides with an existing `apps.<app>.persistentVolumeClaims.<key>` fails rendering:

```
universal-app: apps.web: mounts.data shorthand would create a second claim named "data"
  which already exists under apps.web.persistentVolumeClaims - reference it via pvc.ref instead
```

Fix: use `pvc: {ref: data}` in the mount instead of creation shorthand.

---

## 3. Existing claim (no claim generated)

Use `pvc: {name: <literal>}` in a mount (or `persistentVolumeClaim: {claimName: ...}` in a canonical volume) to reference a pre-existing claim the platform created. The chart renders only the `claimName` reference and generates no PVC:

```yaml
mounts:
  data:
    path: /data
    pvc:
      name: pre-existing-claim
```

Renders as:

```yaml
volumes:
- name: data
  persistentVolumeClaim:
    claimName: pre-existing-claim
```

Prerequisite: the claim must already exist in the release namespace before install, or the pod fails to start (`Pending`/`ContainerCreating` with `MountVolume.SetUpFailed`). The chart never generates plaintext or pre-provisions storage for you.

---

## 4. Lifecycle

### Provisioning and binding

1. `helm install` renders the PVC object; the release tracks it like any namespaced resource.
2. The cluster's StorageClass (default or named) provisions a `PersistentVolume` asynchronously.
3. `kubectl get pvc -n <ns>` shows `Pending` → `Bound`. A claim stays `Pending` when no matching StorageClass/provisioner exists or when `storageClass` names a class that is absent — see §6.

Names are stable across upgrades (deterministic naming, stable selectors), so upgrades never orphan or duplicate claims by name.

### Retention on release deletion

PVCs rendered by this chart are **namespaced, release-tracked resources**. `helm uninstall <release>` removes the PVC objects along with the rest of the release. That is Helm default behavior for namespaced kinds; the chart adds no retain-on-delete annotation and no finalizer override.

What `helm uninstall` does **not** control:

- The backing `PersistentVolume`'s reclaim policy (`Retain` / `Delete`) is set by the StorageClass/platform, not by this chart. With `Retain`, the PV (and its data) survives PVC deletion and must be cleaned up manually. With `Delete`, the PV and backing storage are removed with the PVC.
- For StatefulSets, the chart does **not** render `spec.persistentVolumeClaimRetentionPolicy` (`WhenDeleted` / `WhenScaled`); add it via `apps.<app>.overrides.spec` if you need it.

Because data survival depends on platform policy, **treat `helm uninstall` as destructive to claim objects and potentially to data unless your StorageClass is `Retain` and you back up first**. No guarantee of data preservation is implied.

#### Keeping a chart-created PVC with Helm's resource policy

For a PVC that should remain after Helm uninstall, add the Helm resource-policy annotation through that claim's `annotations` values. The [`examples/pvc-retention/values.yaml`](../examples/pvc-retention/values.yaml) example configures a root claim as follows:

```yaml
persistentVolumeClaims:
  app-data:
    size: 1Gi
    accessMode: ReadWriteOnce
    annotations:
      helm.sh/resource-policy: keep
```

The chart renders this as a PVC metadata annotation. Helm's [`resource-policy: keep`](https://helm.sh/docs/howto/charts_tips_and_tricks/#tell-helm-not-to-uninstall-a-resource) tells Helm to skip deleting the annotated resource when an operation such as `helm uninstall` would otherwise delete it. The PVC is then **orphaned**: Helm no longer manages it. It is not automatically adopted by a later release, and may remain in the namespace after the release is gone. Plan and perform cleanup manually when the claim and its data are no longer needed.

An orphaned claim can conflict with reinstalling the same release and resource name. In particular, Helm warns that `helm install --replace` for a release that was uninstalled while keeping resources can cause problems: the PVC still exists but is no longer managed by that release. Do not assume `--replace` or reusing the release name will adopt or safely reconcile it. Inspect the existing PVC and decide deliberately whether to reuse it as a pre-existing claim, remove it manually (after confirming data handling), or choose a different resource/release name.

The example demonstrates the **rendered annotation only**; the chart's example checks do not run a live `helm uninstall` or prove that a cluster retained a PVC. Helm's annotation controls the PVC object's deletion by Helm, not the backing PV's reclaim behavior. If the PVC is ultimately deleted, whether the PV and backing storage survive still depends on the StorageClass reclaim policy (`Retain` or `Delete`) and platform behavior described above.

### Volume expansion

Expansion is a platform capability, not a chart capability. To expand:

1. Confirm the StorageClass has `allowVolumeExpansion: true` and the CSI driver supports online/offline expansion.
2. Increase `size` in values and run `helm upgrade <release> ... -f values.yaml`. The chart renders the larger `resources.requests.storage`.
3. The cluster resizes the PV and the PVC condition `FileSystemResizePending` clears when the node resizes the filesystem.

The chart does not block expansion, and it does not validate `allowVolumeExpansion`. Shrinking a PVC is **not** supported by Kubernetes — decreasing `size` is rejected by the API server. Documented without guarantees: expansion timing and success depend on the StorageClass and driver.

### Rollback and upgrade

- `helm upgrade` re-renders PVCs from the values you pass now. Changing `storageClass` on an existing bound claim has no effect (`storageClassName` is immutable after binding); you must recreate the claim (new key or new release) to switch classes.
- `helm rollback <release> <revision>` restores the previous revision's manifests, including the previous PVC spec. It does **not** restore data written after that revision, nor does it recreate a deleted backing volume.
- Config/checksum rollout (`checksum/config`) applies to ConfigMaps, not PVCs; changing a PVC's `size` triggers a PVC object update, not a pod rollout (pods mount by claim name).

---

## 5. Backup and restore integration notes

The chart renders PVCs and volumeClaimTemplates only. It ships no backup controller, no Velero/restic hooks, and no `VolumeSnapshotClass`/`VolumeSnapshotContent` objects. Integration is platform-side:

- **VolumeSnapshot** (snapshot.storage.k8s.io v1): if your platform installs the snapshot CRDs and controller, create snapshots against chart-created PVCs by `metadata.name` (`<release>-<app>-<key>`) and restore by `dataSource: {name: <snapshot>, kind: VolumeSnapshot, apiGroup: snapshot.storage.k8s.io}` in a new claim's `dataSource`. The chart's `dataSource`/`dataSourceRef` shorthand passes these through to `spec.dataSource`.
- **Velero/cluster backup**: back up the `PersistentVolumeClaim` resources (namespaced, release-tracked) together with the workloads that reference them; restore recreates claims, and `bound` status follows provisioning.
- **Application-level**: dump/restore inside the container (e.g. `pg_dump` into a mounted PVC path) is independent of the chart; see `mounts.pvc.path` for the mount location.

Test restore procedures against a non-production cluster before relying on them; the chart does not validate that a snapshot controller exists.

---

## 6. Storage-specific troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| PVC stays `Pending` | `kubectl get pvc -n <ns>`; `kubectl describe pvc <claim>`; `kubectl get storageclass` | Provide a default StorageClass or name an existing one via `storageClass`/`global.storageClass`; verify the provisioner and `volumeBindingMode` (`WaitForFirstConsumer` delays binding until pod scheduling) |
| PVC not created at all | `helm template …` output; check `size` present under the claim or mount shorthand | Add `size` (required); ensure the key exists under `persistentVolumeClaims:` (presence-enables) |
| `MountVolume.SetUpFailed` on pod | `kubectl describe pod`; claim referenced by `name` that does not exist | Pre-create the claim in the release namespace, or switch to creation shorthand (`size: …`) so the chart creates it |
| Claim name collision | Render fails with `would create a second claim named …` | Use `pvc: {ref: <key>}` in the mount to reference the existing app-local/root claim |
| Cannot switch storageClass on bound claim | `kubectl get pvc` shows old `STORAGECLASS` | `storageClassName` is immutable; create a new claim (new logical key) and migrate data, or recreate the release |
| Expansion rejected | `kubectl describe pvc` shows `storageClass` without `allowVolumeExpansion` | Platform-side: enable `allowVolumeExpansion` on the StorageClass; chart renders `resources.requests.storage` from `size` and does not block it |
| Data lost after `helm uninstall` | Check StorageClass reclaim policy | Use `Retain` class and back up before uninstall; the chart removes claim objects but does not control PV/data reclamation |

---

## 7. Rendering and validation commands

Render storage for inspection before installing (same release name, namespace, chart version, and values as install):

```console
helm lint . -f values.yaml
helm template my-release . -f values.yaml --namespace apps > render.yaml
grep -n "kind: PersistentVolumeClaim" render.yaml
```

Inspect a deployed release:

```console
helm status my-release --namespace apps
helm get manifest my-release --namespace apps   # includes rendered PVCs
kubectl get pvc -n apps
kubectl describe pvc <claim> -n apps
```

Lint strictness: [`values.schema.json`](../values.schema.json) is applied by Helm to top-level keys and `global`; typos under `persistentVolumeClaims:` (root or app-local) fail before rendering.

---

## 8. What the chart does not do (scope)

- No `PersistentVolume`, `StorageClass`, `VolumeSnapshotClass`, or `VolumeSnapshot` rendering.
- No plaintext secret generation for storage credentials (see [`docs/values.md`](values.md) §6 and §12).
- No `persistentVolumeClaimRetentionPolicy` on StatefulSets; add via `overrides.spec` if needed.
- No operator or backup controller; it runs nowhere and reconciles nothing.
- No guarantee of data retention, expansion success, or bind latency — those are platform/StorageClass properties.

---

*Source of truth: rendered output (`helm template`). This document summarizes chart behavior; the rendered manifests and [`values.schema.json`](../values.schema.json) are authoritative. No guarantees are made about platform-side binding, expansion, reclaim, or backup behavior.*
