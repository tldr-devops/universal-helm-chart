# GitOps with Argo CD

This chart renders Kubernetes manifests; it does not install, configure, or
operate Argo CD, Helm, or any GitOps controller. Use this page when Argo CD (or
another Git controller) is the deployment path. It covers version pinning,
ordering, idempotency, the operator boundary, and rollback limits for chart
workloads and migration Jobs.

> **Scope and safety:** these pages are documentation and local-rendering
> guidance. They do not apply a release, sync an Application, or contact a
> cluster. No cluster was changed while preparing them. Verify every command
> and manifest against your Argo CD/Helm versions and target cluster.

## 1. Deployment paths and the rendered contract

The chart is a manifest renderer. Argo CD is the controller that reads Git,
renders/resolves the source, applies Kubernetes objects, and reports health.
The cluster API server and admission/webhooks enforce the final result.

| Piece | Owns | Does not own |
| --- | --- | --- |
| This chart | Workload/Job/CronPod templates, names/labels, chart-native resources | Argo CD, Helm releases, Git sync, migration execution, ordering, rollback of external state |
| Argo CD controller | Application/ApplicationSet reconciliation, sync ordering within a sync, health/hooks as configured | The chart's migration semantics, database state, or a general cross-Application dependency |
| Kubernetes Job controller | Pod lifecycle, retries up to `backoffLimit`, completion counts, TTL cleanup | Schema/ledger knowledge, exactly-once execution, application-level idempotency |
| Helm (if used) | Release history, hooks, manifest apply/rollback | Database migrations, external data, cross-resource ordering by itself |

The chart can render Argo CD custom resources through
`argocd.applications` / `argocd.applicationSets`
values (`resources.md` §9). Those values are open-ended passthroughs:
the chart adds naming/labels/metadata, keeps `spec` native, and emits
`argoproj.io/v1alpha1` `Application`/`ApplicationSet` objects. It does not
install Argo CD, install the ApplicationSet controller, configure a repository,
or watch/sync the objects it renders. The Argo controller must already be
present and must observe the namespace/cluster where those CRs are created.

Two common paths:

1. **Umbrella Application in Git (preferred for most releases).** Keep the
   `Application` manifest in the Git repository Argo CD watches. It points at
   the chart (OCI/Git/Helm repo) and the chart's values. The chart renders the
   workload; Argo reconciles it. This is the path illustrated by
   [`examples/gitops/README.md`](../examples/gitops/README.md).
2. **Chart-generated child Applications/ApplicationSets.** Use
   `argocd.applications.<name>.spec` or `argocd.applicationSets.<name>.spec`
   when the chart itself should emit the CRs (for example, a platform chart
   creating child apps). Be explicit about ownership: if the same Argo instance
   manages the chart that emits the Application, you have recursive/app-of-apps
   ownership. Use a bootstrap/separate instance/project or deliberate
   app-of-apps wiring. The chart template adds only naming/labels/metadata; it
   does not add sync-wave/hook annotations to the Application CR, so use
   `patches`, a Git-owned manifest, or another controlled mechanism when you
   need Argo lifecycle annotations.

Do not run Helm and Argo CD against the same release/workload as two active
owners. Pick one reconciliation path; direct `kubectl`/`helm` changes can drift
and may be reverted by self-heal or cause apply conflicts.

## 2. Version pinning

Pin every moving piece independently. The chart version, application image,
Argo source revision, and tool/controller versions are separate contracts.

| Artifact | Pin to | Avoid | Verify |
| --- | --- | --- | --- |
| Chart | Exact chart version (`Chart.yaml` currently `1.0.0`) or an immutable OCI digest; for a Git/path source, an immutable commit/tag | `latest`, branch names, floating tags | Registry artifact exists and matches; `helm show chart`/registry query; release tag and `Chart.yaml` |
| Application image | Immutable tag or digest via the app `image` form (`string` or `{repository,tag,digest,pullPolicy}`; see `values.md`) | `latest`, `main`, moving tags | Registry/digest, provenance/scanning, rendered manifest |
| Argo source | Exact `targetRevision`: chart version for OCI/Helm, commit or immutable tag for Git | `main`, `master`, other moving branches | `git show`/`argocd app get`/registry; confirm the revision exists |
| Argo CD/Helm/Kubernetes | Versions you have tested; chart declares `kubeVersion: ">=1.25.0-0"` | Untested major/minor jumps | Release notes, upgrade matrix, offline/API checks appropriate to your environment |

`Chart.yaml` `appVersion: "1.0.0"` is informational; it is **not** a guarantee
that any application image is `1.0.0`. Pin images separately. The release
workflow is tag-driven (`Chart.yaml` version must equal the pushed `vX.Y.Z`
tag), but a version declaration in `Chart.yaml` does not prove that an OCI
artifact or tag is published/available. Confirm the artifact before relying on
it; [`../examples/gitops/README.md`](../examples/gitops/README.md) makes the
same point.

For Argo CD's Helm OCI source form, set `repoURL` to the registry/repository
without the `oci://` prefix, set `chart` to the chart name, and pin
`targetRevision` to the exact chart version. Do not set `path` for this chart
source form. These examples assume Argo CD and (for the ApplicationSet sample)
the ApplicationSet controller and CRDs are already installed, and that the
controller has repository access and the target clusters are registered in
Argo CD. The chart installs neither controller nor CRDs.

Illustrative single-cluster Application (exact version, inline values):

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: demo-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: ghcr.io/tldr-devops/charts
    chart: universal-app
    targetRevision: 1.0.0   # exact chart version, not a branch
    helm:
      valuesObject:
        apps:
          demo:
            image: nginx:1.27
  destination:
    server: https://kubernetes.default.svc
    namespace: demo
  syncPolicy:
    syncOptions:
      - CreateNamespace=true
  revisionHistoryLimit: 10
```

### Argo CD ApplicationSet across registered clusters

This List Generator example targets two clusters that must already be
registered with Argo CD and whose server URLs match the `server` values below.
It generates one Application per element; it does not register clusters or
install/configure Argo CD. Confirm the pinned chart version is published and
the repo is accessible before syncing.

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: demo-apps
  namespace: argocd
spec:
  goTemplate: true
  generators:
    - list:
        elements:
          - name: staging
            server: https://staging.example.invalid
            namespace: demo
          - name: production
            server: https://production.example.invalid
            namespace: demo
  template:
    metadata:
      name: 'demo-{{.name}}'
    spec:
      project: default
      source:
        repoURL: ghcr.io/tldr-devops/charts
        chart: universal-app
        targetRevision: 1.0.0
        helm:
          valuesObject:
            apps:
              demo:
                image: nginx:1.27
      destination:
        server: '{{.server}}'
        namespace: '{{.namespace}}'
```

The `.example.invalid` endpoints are placeholders, not real cluster addresses.
Replace them with the exact URLs of clusters registered in Argo CD. This sample
shows intended manifest structure only; it is not schema- or runtime-validated.

Flux uses a different OCI resource model. An `OCIRepository` source object and
the `HelmRelease` are external Flux custom resources applied to a cluster where
Flux source-controller, helm-controller, and their CRDs are already installed.
The universal-app chart does not install Flux or these CRDs. For example:

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: universal-app
  namespace: flux-system
spec:
  interval: 10m
  url: oci://ghcr.io/tldr-devops/charts/universal-app
  ref:
    semver: '1.0.0'
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: demo-app
  namespace: demo
spec:
  interval: 10m
  chart:
    spec:
      chart: universal-app
      version: '1.0.0'
      sourceRef:
        kind: OCIRepository
        name: universal-app
        namespace: flux-system
  values:
    apps:
      demo:
        image: nginx:1.27
```

The OCIRepository URL and `ref.semver` constrain source selection; the
HelmRelease chart version also pins the release. Verify both APIs against the
installed Flux version and confirm the artifact is published. Configure private
registry access using Flux's supported credential mechanism; do not put
credentials in these manifests. These YAML samples are documentation examples,
not evidence of CRD-schema acceptance or controller behavior.

Notes:

- `targetRevision: 1.0.0` is the chart version, not a Git tag and not an image
  tag. For a Git/path source, use `repoURL`, `path`, and a commit/immutable tag
  in `targetRevision` instead.
- For a private registry, configure Argo CD's repository credential/secret
  mechanism; never put registry or repository credentials in this manifest or
  in the chart values. The chart does not create or rotate credentials.
- `CreateNamespace=true` requires the Argo CD role/permissions to create the
  destination namespace. Review project/role permissions and destination
  scope; do not grant cluster-wide administration as a shortcut.
- Automated sync with `prune`/`selfHeal` is a policy choice. `selfHeal` can
  revert manual changes; `prune` can delete resources removed from Git (see
  rollback/data-protection notes). Start with manual sync or a controlled
  window where the risk warrants it.
- `revisionHistoryLimit` bounds Argo's application history; it does not replace
  database backups or a recovery plan.

For chart-generated Applications, the `spec` is passthrough and open-ended;
validate the rendered object and the Argo CRD schema for your Argo version.
The chart does not add Argo hook/sync-wave annotations to those CRs; use
`patches`, a Git-owned manifest, or another controlled mechanism when lifecycle
annotations matter.

## 3. Ordering

The chart emits ordinary workloads and Jobs; it does **not** emit Helm hooks,
Argo hooks, sync-wave annotations, or dependency edges. Ordering is a
deployment-tool concern, and "resource A was created before resource B" is not
the same as "A completed successfully before B started".

### Argo CD

- **Sync waves** (`argocd.argoproj.io/sync-wave`) order resources within a
  sync; negative waves run before wave 0. Hooks have their own phases and are
  ordered by wave within the phase.
- **Hooks** run in phases: `PreSync` before manifests, `Sync` with manifests,
  `PostSync` after all resources are healthy, `SyncFail` on failure, and
  `PreDelete`/`PostDelete` for application deletion. A `PreSync` Job is the
  usual way to make a migration complete before the new workload is applied.
  `hook-delete-policy` controls cleanup (`HookSucceeded`, `HookFailed`,
  `BeforeHookCreation`); completed hook Jobs can be deleted, so preserve logs
  and evidence outside the hook if you need them.
- Argo maps some Helm hook annotations to Argo hooks (`pre-install`/
  `pre-upgrade` → `PreSync`, `post-install`/`post-upgrade` → `PostSync`,
  `pre-delete`/`post-delete` → `PreDelete`/`PostDelete`). If any Argo hook is
  defined, Argo ignores Helm hooks. Argo does **not** support Helm
  `pre-rollback`/`post-rollback` hooks, and hook deletion/lifecycle semantics
  follow Argo sync phases rather than Helm's per-hook lifecycle.
- Argo syncs Applications independently; the core sync model has no generic
  "Application B must be healthy before Application A" edge. For multi-Application
  ordering, use app-of-apps waves/hooks where supported or orchestrate syncs in
  a pipeline with explicit health/completion checks. Do not assume a parent
  Application automatically gates a child on application readiness.

### Helm

- Helm hooks (`pre-install`, `post-install`, `pre-upgrade`, `post-upgrade`,
  `pre-rollback`, `post-rollback`, `pre-delete`, `post-delete`) are the
  lifecycle ordering mechanism. The chart defines none. `pre-upgrade` runs
  after rendering and before resources are updated; `post-upgrade` runs after
  resources are upgraded. Rollback hooks can run on rollback unless disabled.
- `helm upgrade --wait` alone uses the watcher strategy: it waits for
  readiness, not necessarily Job completion. Add `--wait-for-jobs` when
  `--wait` is set and you need Jobs to complete. If you do not pass `--wait`,
  do not expect a full readiness wait. `--atomic` implies `--wait` and rolls
  back on failed upgrade (subject to its flags); `--timeout` bounds operations;
  `--cleanup-on-fail` allows deletion of new resources created during a failed
  upgrade. `--force` can force delete/recreate replacement, which is destructive
  and can re-run a Job.
- `helm rollback` can run `pre-rollback`/`post-rollback` hooks unless
  `--no-hooks`; `--wait`/`--wait-for-jobs` control waiting, and
  `--force`/`--force-replace` can force replacement. Rollback still does not
  undo database changes (see §6).

### Practical patterns

| Pattern | Ordering guarantee | Use when | Cautions |
| --- | --- | --- | --- |
| Argo single Application + `PreSync` migration Job | Hook completes before manifests are applied | Migration must precede the new workload; one Application | Hook failure aborts sync; runner idempotency; hook deletion/TTL/logs; separate RBAC/image; do not rely on a normal Job as the gate |
| Argo separate Applications/releases | No automatic cross-Application dependency; orchestrate | Independent teams/environments or staged releases | Pipeline must wait for health/Completion; selfHeal/prune can interfere; app-of-apps waves/hooks where supported |
| Helm single release + `pre-upgrade` hook | Hook runs before resources update | Simple Helm release with a migration Job | Chart has no hook; add via a controlled extraObject/raw manifest; hooks are Kubernetes Jobs; `--wait-for-jobs`/`--atomic` for release success |
| Helm separate releases, run sequentially | Your orchestration waits between releases | Migration release then application release | Command/CI must check completion/health; release history and secrets; no database rollback |
| Ordinary Job in the same release | None by itself | Best-effort reports/reindex jobs | May run before/after/in parallel with workloads; completion is not a rollout gate; TTL/self-heal can re-run |

Init containers and startup probes are Pod-local. An init container that waits
for a database does not order a Deployment against a separate Job, and it does
not provide a cross-resource migration lock. CronJobs are scheduled resources;
they are not one-shot migration gates and can overlap unless
`concurrencyPolicy`/operational controls prevent it.

## 4. Idempotency and re-runs

A Kubernetes Job is a retry/execution unit, not a migration ledger. The chart
cannot make a migration idempotent, exactly-once, or safe to re-run. The runner
and your operating procedure must provide that.

| Control | What it does | What it does not guarantee |
| --- | --- | --- |
| `backoffLimit` | Retries failed Job pods up to the limit before the Job is marked failed | Clean resumption, transactionality, or exactly-once; each attempt starts the container from its beginning |
| `backoffLimit: 0` | Disables automatic pod retries; a failed pod fails the Job | That no partial schema/data change occurred, or that a retry is safe |
| `completions`/`parallelism` | Controls successful completion count and concurrent pods | Single execution across separate Jobs/releases/applications |
| `completionMode: Indexed` | Indexed pods with `JOB_COMPLETION_INDEX`; per-index failure controls | Atomicity across shards; a schema migration should usually be one serial unit, not sharded blindly |
| `activeDeadlineSeconds` | Terminates the Job/pod when the active deadline is exceeded | A clean rollback or no partial writes |
| `ttlSecondsAfterFinished` | Deletes a finished Job after the TTL | Log/status retention, audit evidence, or a backup |
| `manualSelector: true` | Emits the stable chart selector plus `manualSelector: true` | Idempotency or a migration lock; it changes which pods the Job tracks and can adopt/conflict with existing pods |
| App-local `configs` checksum | Adds a checksum annotation to the pod template when app-local config data changes | Immunity to replacement; a template change can trigger replacement/re-run |

`examples/database-migration` is deliberately serial:
`completions: 1`, `parallelism: 1`, `backoffLimit: 0`,
`activeDeadlineSeconds: 300`, `ttlSecondsAfterFinished: 3600`, with a
placeholder image and synthetic schema `ux023_disposable`/migration set
`example-v1`. That reduces concurrent execution and automatic retries; it does
not make the runner idempotent or guarantee that a failed/timed-out run left
the schema unchanged. `examples/job` shows a serial `migrate` Job, an indexed
`index-rebuild` (with an init-container wait and per-index failure controls),
a `manual-migrate` Job using `manualSelector: true`, and an `OnFailure`
`nightly-report` Job. See the example READMEs and their `checks.yaml` for the
rendered contracts.

Re-run triggers to plan for:

- **Unchanged manifest:** Helm/Argo normally sees no change and does not create
  a new execution. This is desirable for a completed migration, but it also
  means a new migration needs a deliberate change (new Job name/version, new
  command/args, or a separate workflow), not just a re-sync.
- **Changed Job pod template:** Job pod templates are immutable. Helm may fail
  an upgrade or require replacement (`--force`); Argo may fail or require
  `Replace`/`Force` (documented as destructive and used for Jobs that should
  run every time). Replacement/delete/recreate generally re-runs the Job.
- **Delete/recreate or self-heal:** Argo self-heal can recreate a deleted Job;
  pruning can remove a Job that is no longer in Git; a recreated Job runs
  again. TTL cleanup removes finished Jobs; a later reconcile may recreate one
  if it is still desired.
- **Configuration changes:** app-local `configs` are checksummed into the pod
  template; changing them can change the template and trigger replacement.
  Root config maps referenced by env are not covered by that app-local checksum;
  changing them may not change the Job template.
- **Multiple actors:** two Jobs/releases/Applications targeting the same schema
  can run concurrently. Kubernetes does not provide a cross-resource migration
  lock. Use a database advisory lock/leader election, a single migration
  pipeline, or an explicit queue/guard.

Runner requirements: record applied migration versions/checksums and timestamps;
use an idempotent "already applied" check and a durable lock/transaction;
support resumable steps; distinguish "already applied" from "failed"; verify
the target schema/environment; and avoid blind re-runs after partial failure.
`backoffLimit: 0` reduces surprise retries, but a failed Job still requires
inspection and a deliberate repair/re-run. Prefer a one-shot, versioned Job or
a separate migration workflow with explicit lifecycle ownership over relying
on a long-lived CronJob or a re-sync.

## 5. Operator boundary and responsibilities

| Boundary | Responsible | Must provide / must not assume |
| --- | --- | --- |
| Chart | Correct manifests/names/labels; chart-native resources | No hooks, ordering, migration execution, credentials, CRDs/operators, or external-state rollback |
| Argo CD | Desired-state reconciliation, sync/hook phases, health | Repository credentials, destination/project permissions, hook policies, self-heal/prune choices; not DB state |
| Helm | Release history, hooks, apply/rollback of Kubernetes objects | Migration semantics, DB data, cross-resource ordering; `--atomic` is not a DB rollback |
| Job controller | Pod retries/completion/TTL | Migration ledger, exactly-once, clean resume, data rollback |
| External operators/CRDs | Reconcile their CRs (External Secrets, Sealed Secrets, cert-manager, Gateway API, KEDA, Prometheus, etc.) | Installation/CRDs/operators; the chart only renders CRs. See `resources.md` §§3–9 |
| Human/pipeline | Approval, image provenance, migration runner, secrets, recovery | Git/source-of-truth discipline; audit; backup/restore test; not a substitute for a migration tool's guarantees |

Service accounts/RBAC: the chart can generate an app ServiceAccount
(`apps.<name>.serviceAccount`, automount off by default) and render your RBAC
objects, but it does not grant meaningful permissions for a migration runner.
A migration that only talks to a database may need no Kubernetes API permissions;
if it needs ConfigMaps/Secrets/PVCs/CRDs or another API resource, grant the
least privileged Role/RoleBinding (or cluster-scoped role only with explicit
approval and `global.allowClusterScopedResources` for chart-generated cluster
resources). Do not use cluster-admin or a broad default ServiceAccount.
`automountServiceAccountToken` can be false when the runner does not need the
Kubernetes API.

Secrets/credentials: the chart has no plaintext secret generation. Use your
existing secret injection/external-secret mechanism; keep database and registry
credentials out of values, Git, rendered manifests, logs, and chat. The
migration fixture intentionally omits DB wiring. Ensure image pull credentials,
registry access, network egress to the database, and any required secrets are
available to the runner; use NetworkPolicy/security boundaries where appropriate.

GitOps/operator discipline: Git is the source of truth for the Argo path.
Direct cluster changes may be reverted by self-heal or cause drift; use the
Git pipeline/approval for changes. Argo sync windows/manual sync and Helm
`--atomic` are controls, not guarantees of correctness. The chart does not
enforce approvals, secret access, image scanning, or migration safety. For
chart-generated Applications, remember the controller/ownership boundary: the
chart renders the CR, and Argo/ApplicationSet controllers must be available to
act on it.

## 6. Rollback limits

### Helm

- `helm rollback` restores Kubernetes objects to a previous release revision.
  It can run `pre-rollback`/`post-rollback` hooks if they exist (the chart has
  none) unless `--no-hooks`; `--wait`/`--wait-for-jobs` control waiting.
  `--force`/`--force-replace` can force delete/recreate. `--history-max`
  bounds retained revisions (default 10; 0 means no limit per Helm docs).
- Helm rollback does **not** run down migrations by itself, does not restore a
  database, and does not restore PVC/volume data. It may delete, replace, or
  leave Jobs depending on the revision/manifest; a migration Job in the target
  revision may not re-run, or a replacement may re-run it. Do not treat Helm
  rollback as a migration undo. `helm rollback` after an uninstalled release
  or pruned history may be unavailable.
- `--atomic` rolls back a failed upgrade; it is not a general "undo the
  migration" operation. A failed pre-upgrade hook can prevent the update, but
  any external side effects already performed by the hook/job are not
  automatically reversed.

### Argo CD

- `argocd app rollback` (or syncing a previous revision) moves the Application
  to a prior desired state. It is not a database restore and does not undo
  schema/data changes. Git remains at the current commit unless you revert it;
  with automated self-heal, a temporary rollback can be re-applied from Git.
  For a durable rollback, revert the Git change (or suspend automated sync)
  and verify the result.
- Argo's sync/prune/delete behavior can remove resources that are absent from
  the target revision. Use `Prune=false`/resource-level protections (and
  `Delete=false`/resource-policy keep where appropriate for your Argo version
  and app-delete semantics) for data-bearing resources; do not assume rollback
  preserves them. Helm's default uninstall behavior for PVCs differs from Argo
  prune; verify both paths.
- Argo does not support Helm `pre-rollback`/`post-rollback` hooks. Do not rely
  on hook execution during Argo rollback; verify the behavior for your Argo
  version/operation. Argo rollback is per Application (and its manifests); it
  is not a cluster-wide or operator rollback.

### Data, Jobs, and failed migrations

- Schema migrations are normally forward-only. Prefer expand/migrate/contract
  steps: add compatible schema, migrate/verify, roll out code that uses it, and
  remove obsolete structures in a later planned step. Keep old and new app
  versions compatible where the rollback window requires it.
- Back up / verify point-in-time recovery before destructive migrations; test
  the restore path. PVCs and volume data are not reverted by application
  rollback. Helm uninstall does not delete PVCs by default (use
  `--delete-pvc` only intentionally); Argo pruning can delete resources removed
  from Git when pruning is enabled. Protect data-bearing resources explicitly.
- `ttlSecondsAfterFinished` deletes finished Jobs; logs/status are not a
  backup. Ship logs/evidence elsewhere if you need post-failure forensics.
  `activeDeadlineSeconds` expiry and `backoffLimit: 0` do not guarantee that a
  run stopped cleanly or that no partial writes occurred.
- If a migration fails or is terminated: inspect Job/pod status and logs, the
  migration history/locks, and the actual schema/data state. Determine whether
  the run is partial. Do not blindly re-run and do not assume chart rollback
  fixed it. Prefer a forward-fix/repair or a tested restore; use a migration
  tool's down path only if it is tested and safe for this schema/data. For an
  indexed job, inspect per-index results; a reindex may be idempotent while a
  schema migration is not. For a running migration, follow your operational
  runbook (including the runner/DB session); deleting the Job/pod is not a
  clean rollback and may leave partial work.

## 7. Verification and limits

Local checks used to prepare these pages (no cluster, no registry write, no
commit):

```bash
# Render the Job fixtures; inspect the emitted Job contracts.
helm template demo . -f examples/job/values.yaml --namespace demo
helm template demo . -f examples/database-migration/values.yaml --namespace demo
helm template demo . -f examples/integrations/values.yaml --namespace demo

# Project quality gate (offline lint/render/assertions over examples).
./tests/run-tests.sh
```

Observed during preparation: `examples/job` renders four Jobs; ordinary Jobs
omit `spec.selector`/`manualSelector`, while the `manual-migrate` fixture emits
the stable selector with `manualSelector: true`; Job `restartPolicy` defaults to
`Never` (the `nightly-report` fixture uses `OnFailure`). The database-migration
fixture renders one serial Job with `backoffLimit: 0`, `completions: 1`,
`parallelism: 1`, a 300s active deadline, and 3600s TTL. The integrations
fixture renders `argoproj.io/v1alpha1` `Application`/`ApplicationSet` objects.
The chart contains no `helm.sh/hook` or `argocd.argoproj.io/hook` annotations
in its templates (users can add hook annotations through `extraObjects`).

Not verified / not claimed: a live Argo sync/rollback, a live Helm upgrade or
cluster API dry-run, registry publication/availability, migration execution
against a real database, and operator/controller behavior in your cluster. The
offline project gate and rendered manifests do not prove application-level
migration idempotency, database correctness, or runtime ordering. Use the
project's API dry-run/environment tests and your own release/rollback rehearsal
for those claims. Any command in this page is a template; substitute your
chart path, release name, namespace, and verified artifact/revision.
