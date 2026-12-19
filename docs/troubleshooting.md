# Troubleshooting

Categorized symptoms, diagnostic checks, and fixes for the Universal Helm Chart. This guide covers chart-level diagnosis; operator- and platform-side issues point at the corresponding CRD/controller, which this chart does not install or run.

Render first: reproduce with the **same** release name, namespace, chart version, and values file(s) as the failing command. Most "works on my machine" failures are version or values drift between render, install, and upgrade.

Related: [`docs/values.md`](values.md), [`docs/resources.md`](resources.md), [`docs/storage.md`](storage.md), [`../README.md`](../README.md).

No behavior here is guaranteed beyond what `helm template` renders. Platform-side outcomes (CRD admission, controller reconciliation, PV binding) depend on the cluster.

---

## 1. Diagnosis approach (render outward)

Work from the render outward, always with identical release name, namespace, chart version, and values:

1. **Does it render?** `helm lint` and `helm template`. Chart validation aborts with `universal-app: …` naming the offending key.
2. **What is deployed?** `helm status`, `helm history`, `helm get manifest`, `helm get values -a`.
3. **Are workloads ready?** `kubectl get pods,deployments,statefulsets,pvc -n <ns>`, then `kubectl describe` / `kubectl logs` on the failing object and `kubectl get events -n <ns> --sort-by=.lastTimestamp`.
4. **Is the platform involved?** Missing CRDs, rejected route status, Pending PVCs, image-pull errors — these are cluster-side, not chart errors.

---

## 2. Render debugging

### `helm lint` — fail-fast validation

Runs chart validation and [`values.schema.json`](../values.schema.json) strictness against top-level keys and `global`. Use it before every install/upgrade:

```console
helm lint . -f values.yaml
```

A chart-validation failure aborts with a `universal-app: …` message naming the offending key (for example an unknown top-level key under `global:` is rejected by strict schema).

### `helm template --debug` — inspect rendered manifests

Render without touching the cluster, including invalid-YAML output when a template errors:

```console
helm template my-release . -f values.yaml --namespace apps --debug > render.yaml
```

- Review `render.yaml` for the objects your values enable.
- `helm template` never installs anything; it is safe to repeat.
- Omit `--debug` when rendering succeeded; `--debug` shows the invalid YAML that caused a parse/render error.
- With `--debug`, `helm template` exits non-zero on a render failure but still emits the partial documents produced before the failure.

If `helm lint` / `helm template` fail **before rendering any of your resources**, the error may come from the chart's own templates rather than your values — read the template path and message (e.g. a parse error in `templates/NOTES.txt` blocks the whole command in this checkout; PVC and workload documents still render correctly ahead of it). That is a chart-template condition, not a values problem.

### Inspect a deployed release

```console
helm status my-release --namespace apps
helm history my-release --namespace apps          # pick a revision
helm get manifest my-release --namespace apps     # rendered documents of a revision
helm get values my-release --namespace apps -a    # values the release was built from
```

---

## 3. Validation errors with fix suggestions

Chart validation failures abort rendering with `universal-app: …`. Common cases:

| Symptom (render error) | Likely cause | Fix |
|---|---|---|
| `apps.<key>: unsupported workload type "X" (allowed: Deployment, StatefulSet, DaemonSet, Job, CronJob, Pod)` | `type:` typo or unsupported value | Set `type` to one of the allowed values (default `Deployment`). |
| `apps.<key>: missing image (required for the implicit main container)` | Implicit container mode with no `image` | Add `image:` or switch to explicit `containers:` map. |
| `apps.<key>: 'containers' must be a non-empty map of named containers` | `containers:` empty or not a map | Provide at least one named container, or remove `containers:` for implicit mode. |
| `apps.<key>: ambiguous configuration - app-level container field "image" cannot be combined with explicit 'containers'` | `containers:` plus implicit fields | Use either implicit shorthand (`image`, `ports`, `env`, …) or explicit `containers:` — not both on one app. |
| `apps.<key>: CronJob requires a 'schedule' field` | CronJob without `schedule` | Add `schedule: "0 3 * * *"` (or remove `type: CronJob`). |
| `apps.<key>: restartPolicy must be Never\|OnFailure, got "X"` | Invalid `restartPolicy` for Job/CronJob | Use `Never` or `OnFailure` for Jobs/CronJobs; `Always|OnFailure|Never` for Pods; unset for Deployments/StatefulSets/DaemonSets. |
| `service ref "<name>" does not match any chart-managed service` | `service.ref` resolves nothing | Define the service under `apps.<owner>.services.<name>` or root `services.<name>`, or use `service.name` (literal) with a numeric port. |
| `service reference must use either 'ref' or 'name', got both` | PVC/service spec has both `ref` and `name` | Use exactly one: `ref` for chart-managed, `name` for literal. |
| `mounts.<key> shorthand would create a second claim named "<key>" which already exists` | Mount `pvc.size` collides with `apps.<app>.persistentVolumeClaims.<key>` | Use `pvc: {ref: <key>}` in the mount to reference the existing claim. |
| `persistentVolumeClaims.<key>: missing size` | Creation shorthand without `size` | Add `size: 5Gi` (required), or use `pvc: {ref: …}` / `pvc: {name: …}` to reference an existing claim. |
| `<kind> requires global.allowClusterScopedResources: true` | Cluster-scoped kind without opt-in | Set `global.allowClusterScopedResources: true` (ClusterRole, ClusterRoleBinding, ClusterSecretStore, ClusterIssuer, CiliumClusterwideNetworkPolicy). |

`values.schema.json` is strict at the top level and under `global` (`additionalProperties: false`), so a mistyped key fails before any manifest renders. App-level and operator-native structures remain open-ended — verify those in `helm template` output.

---

## 4. Common CRD missing errors

The chart renders custom resources but installs **no CRDs and no operators**. If a CRD-backed object's CRD is absent, the API server rejects it at install/apply time (not at `helm template` time — Helm has no cluster to ask). Symptom: `helm install` succeeds but `kubectl apply`/`kubectl get <kind>` fails, or the object never becomes ready.

| Kind (apiVersion) | Feature enabled by | Missing-CRD symptom | Platform fix |
|---|---|---|---|
| `HTTPRoute`/`GRPCRoute` `gateway.networking.k8s.io/v1` | `apps.*.routes.http/grpc` | `no matches for kind "HTTPRoute" ...` | Install Gateway API CRDs + a Gateway controller |
| `TCPRoute`/`UDPRoute`/`TLSRoute` `gateway.networking.k8s.io/v1` | `apps.*.routes.tcp/udp/tls` | `no matches for kind "TCPRoute" ...` or requested version unavailable | Install the chosen release's appropriate experimental Gateway API CRDs and a supporting controller; upgrade if installed CRDs serve only `v1alpha2` |
| `ExternalSecret`/`SecretStore` `external-secrets.io/v1` | `apps.*.secrets.*.externalSecret`, root `externalSecrets:` | `no matches for kind "ExternalSecret"` | Install External Secrets operator + CRDs |
| `ClusterSecretStore` `external-secrets.io/v1` | root `clusterSecretStores:` (+ `global.allowClusterScopedResources: true`) | `no matches for kind "ClusterSecretStore"` | Install ESO CRDs + cluster-scoped opt-in |
| `SealedSecret` `bitnami.com/v1alpha1` | `apps.*.secrets.*.sealedSecret`, root `sealedSecrets:` | `no matches for kind "SealedSecret"` | Install Sealed Secrets controller + CRD |
| `Certificate`/`Issuer` `cert-manager.io/v1` | `certificates:`, `issuers:` | `no matches for kind "Certificate"` | Install cert-manager + CRDs |
| `ClusterIssuer` `cert-manager.io/v1` | `clusterIssuers:` (+ opt-in) | `no matches for kind "ClusterIssuer"` | Install cert-manager + cluster-scoped opt-in |
| `ScaledObject` `keda.sh/v1alpha1` | `autoscaling.type: KEDA` | `no matches for kind "ScaledObject"` | Install KEDA + CRD |
| `ServiceMonitor`/`PodMonitor`/`PrometheusRule` `monitoring.coreos.com/v1` | `monitoring.*` | `no matches for kind "ServiceMonitor"` | Install Prometheus operator + CRDs |
| `CiliumNetworkPolicy` `cilium.io/v2` | `ciliumNetworkPolicies:` | `no matches for kind "CiliumNetworkPolicy"` | Install Cilium + CRDs |

Confirm with:

```console
kubectl get crd | grep <kind>
kubectl api-resources | grep <kind>
```

A rendered object whose CRD is missing shows `Unknown` kind or fails admission; the chart only renders the custom resource — reconciliation is the operator's job. See the prerequisites table in [`../README.md`](../README.md) and [`docs/resources.md`](resources.md) §§2–9.

---

## 5. Resource quota and limit issues

`ResourceQuota` and `LimitRange` are namespace-scoped platform objects this chart does **not** render. If your namespace has them, pods without explicit `resources.requests`/`limits` may be rejected at admission or silently defaulted.

| Symptom | Check | Fix |
|---|---|---|
| Pod stuck `Pending` / `failedScheduling` with `Insufficient cpu|memory` | `kubectl describe pod <pod> -n <ns>`; `kubectl get resourcequota,limitrange -n <ns>` | Add `resources.requests`/`limits` to the app, or adjust the namespace quota; quota is platform-owned, not chart-owned. |
| Pod rejected `exceeded quota` | `kubectl describe pod` shows quota rejection | Reduce requests, raise the quota, or target another namespace. |
| Container killed `OOMKilled` | `kubectl get pod` shows `OOMKilled`; `kubectl describe pod` | Raise `resources.limits.memory` (chart renders what you set; it does not enforce defaults). |
| `resources:` not reaching containers | `helm get manifest` / `helm template` output | Confirm `resources` is set on the app or container, not only under `global` (app-level wins; `global.resources` deep-merges per key). |

Resource defaults: `global.resources` applies to all containers as a deep-merged default; app/container `resources` win per key. The chart hardens the default container securityContext (`allowPrivilegeEscalation: false`, drop `ALL`) but does not force `readOnlyRootFilesystem`, `runAsNonRoot`, or fixed UIDs — some images need exceptions.

---

## 6. Storage and PVC issues

Cross-reference: [`docs/storage.md`](storage.md).

| Symptom | Check | Fix |
|---|---|---|
| PVC stays `Pending` | `kubectl describe pvc <claim> -n <ns>`; `kubectl get storageclass` | Provide a default StorageClass or name one via `storageClass`/`global.storageClass`; verify provisioner and `volumeBindingMode` (`WaitForFirstConsumer` binds only when the pod schedules). |
| Claim not created | `helm template … \| grep PersistentVolumeClaim` | Add `size` (required for creation shorthand); ensure the key is present under `persistentVolumeClaims:` (presence-enables). |
| `MountVolume.SetUpFailed` | `kubectl describe pod`; claim referenced by `name` | Pre-create the claim in the release namespace, or switch to creation shorthand (`size: …`) so the chart creates it. |
| Cannot switch storageClass on bound claim | `kubectl get pvc` shows old STORAGECLASS | `storageClassName` is immutable after binding; create a new claim (new logical key) and migrate data. |
| Expansion rejected | `kubectl describe pvc` | StorageClass must have `allowVolumeExpansion: true`; the chart renders `resources.requests.storage` from `size` and does not block expansion, but cannot guarantee it. |
| Data loss after `helm uninstall` | StorageClass reclaim policy | PVCs are release-tracked namespaced resources removed by `helm uninstall`; PV/data reclamation (`Retain`/`Delete`) is platform-controlled. Back up before uninstall. |

---

## 7. Image pull and container start

| Symptom | Check | Fix |
|---|---|---|
| `ImagePullBackOff` / `ErrImagePull` | `kubectl describe pod`; image registry reachability | Confirm the image is pullable by the cluster; attach pull secrets via `global.imagePullSecrets` or app-level `imagePullSecrets` for private images. |
| `CrashLoopBackOff` | `kubectl logs <pod>`; `kubectl describe pod` | Check container `command`/`args`/`env`; image entrypoint vs. chart `command` mismatch is common. |
| `ContainerCreating` stuck | `kubectl describe pod` events; PVC binding | Often a PVC that never binds (see §6) or a `secret:`/`config:` mount referencing a missing ConfigMap/Secret. |

`global.imageRegistry` prefixes images lacking a registry host. `digest` wins over `tag` in structured image specs.

---

## 8. Gateway API routes not accepted

The chart rendering a Route is **not** proof the platform accepted it. After install:

```console
kubectl get httproute -n <ns>
kubectl describe httproute <route> -n <ns>
```

Look for status conditions `Accepted` and `Programmed`. Common causes:

- Gateway API CRDs absent (§4) → API server rejects the Route.
- No `GatewayClass`/`Gateway`, or `parentRefs[].sectionName` does not match a listener name → route stays not-`Accepted`.
- `parentRefs` missing or empty → render fails (`every route requires a non-empty parentRefs list`).
- `rules:` and `port:` shorthand both set → render fails (exactly one traffic definition required).
- Cross-namespace parent/backend blocked by controller policy → check the Route's status `reason`, do not assume acceptance.

The chart never creates a `Gateway`, `GatewayClass`, or Gateway API CRDs (§7, [`docs/values.md`](values.md) "Gateway API routes"). See [`docs/resources.md`](resources.md) §2 for the full route contract.

---

## 9. Upgrade, rollback, uninstall

| Symptom | Check | Fix |
|---|---|---|
| Upgrade drops resources | Compare `helm get values -a` before/after | Lists replace on merge (`hostnames`, `tolerations`, `imagePullSecrets`, `patches`, `extraObjects`, `command`/`args`); re-supply complete lists in the upgrade values file. |
| Values not carried over | You passed `--set`/extra `-f` at install but not at upgrade | `helm upgrade --install` does not remember prior `--set`; pass `--reset-values` and re-supply everything, or `--reuse-values` to start from the last release's values. Choose deliberately. |
| Rollback doesn't restore data | `helm rollback` restores manifests only | A rollback returns manifests to that revision; it does not undo data written to PVCs or remove platform objects the chart never owned. |
| `helm uninstall` leaves data | PVCs removed; backing PV depends on StorageClass reclaim policy | `Retain` keeps the PV/data (manual cleanup); `Delete` removes it. Back up before uninstall. |

```console
helm history my-release --namespace apps
helm rollback my-release <revision> --namespace apps
helm status my-release --namespace apps
helm uninstall my-release --namespace apps
```

---

## 10. Commands reference

Render-first diagnostics (same release, namespace, chart version, values as the failing command):

```console
helm lint . -f values.yaml
helm template my-release . -f values.yaml --namespace apps --debug > render.yaml
helm template my-release . -f values.yaml --namespace apps | grep -n "kind:"
helm status my-release --namespace apps
helm history my-release --namespace apps
helm get manifest my-release --namespace apps
helm get values my-release --namespace apps -a
```

Cluster-side inspection:

```console
kubectl get pods,deployments,statefulsets,pvc -n <ns>
kubectl describe pod|pvc|httproute <name> -n <ns>
kubectl logs deploy/<name> -n <ns>
kubectl get events -n <ns> --sort-by=.lastTimestamp
kubectl get crd
kubectl get storageclass
kubectl get resourcequota,limitrange -n <ns>
```

Release lifecycle:

```console
helm install my-release . -f values.yaml --namespace apps --create-namespace
helm upgrade my-release . -f values.yaml --namespace apps
helm rollback my-release <revision> --namespace apps
helm uninstall my-release --namespace apps
```

---

*Source of truth: rendered output (`helm template`) and [`values.schema.json`](../values.schema.json). This guide describes symptoms and checks; it does not guarantee platform-side admission, reconciliation, binding, or data outcomes.*
