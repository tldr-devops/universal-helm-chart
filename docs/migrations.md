# Database migrations with chart Jobs

This chart can render a one-shot Kubernetes `Job` for a database migration.
The chart does **not** contain a migration runner, schema ledger, lock,
transaction manager, down-migration path, or rollback for database state. The
Job is an execution unit; your runner and operating procedure provide migration
safety. Use this page for versioned, idempotent, one-shot migrations and for
understanding what the chart does and does not guarantee.

> **Scope and safety:** these pages are documentation and local-rendering
> guidance. No cluster, database, registry, or Git remote was changed. The
> reference fixture uses a synthetic schema and a placeholder image; it is not
> a working database connection and contains no credentials.

## 1. Contract: what the chart emits and does not emit

For `apps.<name>` with `type: Job`, the chart renders an ordinary
`batch/v1` Job from the app values. It does not add Helm/Argo hook annotations,
sync-wave annotations, dependency edges, a migration ledger, or a wait for an
external database. Ordinary Jobs omit `spec.selector` and `spec.manualSelector`;
the Job controller generates its own selector. `manualSelector: true` is an
explicit opt-in that emits the stable chart selector together with
`manualSelector: true`; it is not a migration lock and changes which pods the
Job tracks. The chart sets `restartPolicy: Never` for Jobs unless the app sets
another Job-valid value (for example, the `nightly-report` fixture uses
`OnFailure`).

Relevant Job fields (also summarized in `values.md`):

| Field | Behavior / caveat |
| --- | --- |
| `image` | String or `{repository,tag,digest,pullPolicy}`; a digest wins over a tag. Pin an approved artifact; the fixture uses an unmistakable placeholder. |
| `command` / `args` | Container entrypoint/arguments. Indexed jobs can use `$(JOB_COMPLETION_INDEX)`. |
| `completions` / `parallelism` | Successful completion count and maximum concurrent pods. Serial migration: both `1`. |
| `completionMode: Indexed` | Indexed pods with `JOB_COMPLETION_INDEX`; use for sharded/idempotent work, not for blindly sharding a schema migration. |
| `backoffLimit` | Failed-pod retries before the Job is failed. `0` disables automatic retries; it does not prevent partial work. |
| `backoffLimitPerIndex` / `maxFailedIndexes` | Indexed-job controls (used by the indexed fixture); validate against your cluster/API version. |
| `activeDeadlineSeconds` | Job active deadline; expiry terminates/fails the Job. It is not a clean rollback. |
| `ttlSecondsAfterFinished` | Deletes a finished Job after the TTL. It is not log/backup retention. |
| `suspend` | Can pause Job execution at creation/according to your workflow; it is not a generic way to stop a running migration safely. |
| `serviceAccountName` / `serviceAccount` | Use an existing SA by name, or app-local `serviceAccount` to let the chart generate `<release>-<app>` (automount off by default). The chart does not grant API permissions. |
| app-local `configs` | The chart can add a checksum annotation to the pod template when app-local config data changes; that template change can trigger replacement/re-run. This is not a general guarantee for every referenced ConfigMap. |

`examples/job` demonstrates a serial `migrate` Job, an indexed
`index-rebuild` with an init-container wait and per-index failure controls, a
`manual-migrate` Job using `manualSelector: true`, and an `OnFailure`
`nightly-report` Job. `examples/database-migration` is the migration-specific
fixture described next.

## 2. Reference fixture: `examples/database-migration`

The fixture renders one Job:

- Image: `registry.example.invalid/replace-me/migration-runner:replace-with-version`
  (a placeholder, not a published image).
- Command: `/migration/run`; arguments include `--target synthetic`,
  `--schema ux023_disposable`, and `--migration-set example-v1`.
- `completions: 1`, `parallelism: 1`, `backoffLimit: 0`,
  `activeDeadlineSeconds: 300`, `ttlSecondsAfterFinished: 3600`.
- No database endpoint, credentials, or Secret wiring.

Its README states the important limits: the Job is serial and has no automatic
pod retry, but that does **not** make the migration idempotent, guarantee
exactly-once execution, or prevent another user/release workflow from creating
a Job. The runner must detect already-applied migrations and tolerate re-entry,
or the operator must inspect the database/Job outcome before retrying. A
timed-out or failed Job must not be assumed to have left the schema unchanged.
The chart emits an ordinary Job, not a Helm hook; a normal upgrade does not
rerun an unchanged completed Job, while changing the pod template may cause
Kubernetes to reject an in-place update because the template is immutable.
Use a deliberately versioned Job name or a separate migration workflow that
owns the Job lifecycle. No Helm pre/post-upgrade ordering or application rollout
coordination is promised.

See `examples/database-migration/values.yaml`,
`examples/database-migration/checks.yaml`, and its README for the rendered
contracts.

Adapting the fixture (illustrative only; replace the placeholder and use your
approved runner/identity):

```yaml
apps:
  migrate:
    type: Job
    image:
      repository: registry.example.com/team/migration-runner
      digest: sha256:<pinned-digest>
    command: [/migration/run]
    args: ["--migration-set", "2026.12.1"]
    serviceAccountName: migration-runner   # existing SA; chart adds no permissions
    backoffLimit: 0
    completions: 1
    parallelism: 1
    activeDeadlineSeconds: 1800
    ttlSecondsAfterFinished: 86400
    env:
      DB_HOST:
        secret:
          name: db-credentials   # literal existing Secret; no credential value here
          key: host
```

Use `secret.ref` only for chart-managed/external/sealed secrets; use `secret.name`
for a literal existing Secret (or mount secrets/volumes through your normal
mechanism). Keep credentials out of values, Git, rendered manifests, logs, and
chat. Set resource requests/limits, security context, and network policy as
appropriate for your environment. If the runner needs the Kubernetes API, grant
a dedicated least-privilege Role/RoleBinding; if it does not, leave the SA
token automounted off and avoid unnecessary RBAC.

## 3. Ordering with application workloads

The chart has no cross-resource ordering. A migration Job in the same release
may run before, after, or concurrently with a Deployment depending on the
tool/settings; its completion is not automatically a rollout gate. For the
tool-specific mechanisms (Argo sync waves/hooks, Helm hooks,
`--wait`/`--wait-for-jobs`/`--atomic`, and their limits), see
[`gitops.md`](gitops.md) §3. The migration-specific requirements are:

- **Make the migration a gate, not a side effect.** Use a `PreSync` Argo hook
  Job or a Helm `pre-upgrade` hook, or a separate migration release/workflow
  that your pipeline explicitly waits for before deploying the new app. A normal
  Job in the same release is not sufficient.
- **Failure should stop the rollout.** A failed PreSync/pre-upgrade hook should
  abort the sync/upgrade (with the tool's atomic/rollback behavior). Verify
  that your tool and hook settings actually do this; do not assume a normal
  Job failure does.
- **Keep old and new code compatible during the window.** Prefer
  expand/migrate/contract: add schema/state that old and new code can use,
  migrate and verify, roll out the code that depends on it, and remove obsolete
  structures later. Avoid dropping/renaming columns or changing semantics in a
  single step when a rollback or old-version window is possible.
- **Size the deadline and the rollout.** `activeDeadlineSeconds` must cover the
  longest expected runner time plus overhead; a deadline that expires mid-migration
  fails the Job without guaranteeing a clean schema state. Migration duration,
  locks, and replication/backup behavior are runner/database concerns.
- **Init containers are Pod-local.** An init container that polls a database
  delays that Pod and can consume retry behavior; it does not order a
  Deployment against a separate Job or provide a cross-resource lock. Use it
  only for a bounded wait, and test failure/retry behavior.
- **CronJobs are not one-shot migration gates.** A scheduled Job can overlap
  or run at an unexpected time; if you must use one, set `concurrencyPolicy`
  (`Forbid`/`Replace`), `startingDeadlineSeconds`, and history limits, and
  still use runner-side idempotency/locking. Prefer a one-shot Job/workflow
  for production migrations.

A PreSync/hook migration is still a Kubernetes Job: it needs its own image,
identity, RBAC (if any), secrets/network access, and idempotency. Hook
deletion/TTL can remove the Job after success; preserve logs/evidence outside
the hook if needed. If you use Argo with a Helm source, remember that Argo maps
some Helm hook annotations and ignores Helm hooks when any Argo hook is defined;
Argo does not support Helm pre/post-rollback hooks. See
  [`gitops.md`](gitops.md) §3 for the mapping and constraints.

## 4. Idempotency, retries, and failure

A Job retry runs the container again from the beginning (subject to the image
and any external state). Kubernetes does not roll back database writes, and
`backoffLimit` does not know about schema state.

| Control / situation | Effect | Limit |
| --- | --- | --- |
| `backoffLimit` | Retries failed pods up to the limit; then fails the Job | Each attempt re-runs the container; partial work may repeat |
| `backoffLimit: 0` | No automatic pod retries; a failure fails the Job | No clean resume; still inspect and decide deliberately |
| `completions`/`parallelism` | Controls successful completion/concurrency | Does not serialize separate Jobs/releases/Applications |
| `completionMode: Indexed` + per-index controls | Per-index completion/failure behavior | Not atomic across shards; schema migrations usually need a serial unit |
| `activeDeadlineSeconds` | Terminates/fails the Job at the deadline | No clean rollback; partial writes may remain |
| `ttlSecondsAfterFinished` | Deletes the finished Job | Loses status/logs locally; not a backup |
| Unchanged manifest | Helm/Argo generally do not create a new execution | A new migration still needs a deliberate change/workflow |
| Changed pod template | Job template is immutable; Helm/Argo may fail or replace | Replacement/delete/recreate generally re-runs the Job |
| Self-heal/prune/delete | Argo can recreate a deleted Job or prune one absent from Git | A recreated/pruned-and-recreated Job can re-run; TTL cleanup can remove evidence |
| App-local config checksum | Template annotation changes with app-local config data | Not a general guarantee; changing it can trigger replacement/re-run |

Re-run triggers to design for: Helm `--force`/replacement, Argo
`Replace`/`Force` (documented as destructive, e.g. for Jobs that should run
every time), Argo self-heal/prune, manual deletion, TTL, a new Job name/version,
or another pipeline creating a Job. Multiple actors targeting the same schema
can run concurrently; use a database advisory lock/leader election, a single
migration pipeline, or an explicit queue/guard. `completions: 1` and
`parallelism: 1` reduce concurrency within one Job; they do not lock the
database against other Jobs.

Runner expectations:

- Record applied migration versions, checksums, timestamps, and environment/schema
  identity in a durable ledger (or use the migration tool's existing ledger).
- Make each migration idempotent or explicitly resumable; use transactions and
  database locks appropriately; support "already applied" as success, not error.
- Distinguish "already applied", "failed before changes", and "failed/partial";
  emit clear logs/exit codes. Do not treat a non-zero exit as proof of no changes.
- Verify the target environment/schema and the runner artifact before execution;
  use a disposable/test schema for rehearsal and a backup/PITR check for
  production where applicable.
- For an indexed job, inspect per-index results. A reindex may be idempotent
  while a schema migration is not; do not assume one behavior transfers.

The fixture's `backoffLimit: 0` and serial settings are a deliberate choice to
avoid surprise automatic retries and concurrent shards. They are not a
substitute for runner idempotency. If a run fails or is terminated: inspect
Job/pod status and logs, the migration ledger/locks, and the actual schema/data;
determine whether it is partial; then forward-fix/repair or restore from a
tested backup. Do not blindly re-run, and do not assume chart/Argo rollback
fixed the database. Test failure, partial, re-entry, and concurrent scenarios
against a disposable database; CI/offline chart checks cannot validate database
behavior.

## 5. Operator boundary, permissions, and secrets

- **Runner artifact:** use an approved, version-pinned (prefer digest) image
  with a known provenance/scan result. Do not use `latest` or a placeholder in
  production. The fixture's `registry.example.invalid` image is intentionally
  unusable.
- **Identity:** use a dedicated ServiceAccount. The chart can generate an
  app-local SA (`serviceAccount`) with automount off by default, or you can set
  `serviceAccountName` to an existing SA. It does not create permissions. If
  the runner needs Kubernetes API access (for example, to create/config map or
  watch resources), grant the least privileged Role/RoleBinding; prefer no API
  access for a pure database client. Avoid cluster-admin/default SA broad
  bindings. Cluster-scoped chart resources require
  `global.allowClusterScopedResources` and explicit review; that is a chart
  gate, not a substitute for operator/cluster policy.
- **Secrets:** the chart has no plaintext secret generation. Use existing
  Secrets/external-secrets/Sealed Secrets and the chart's reference syntax
  (`secret.ref` for chart-managed/external/sealed; `secret.name` for a literal
  Secret) or volumes. Keep credentials out of values, Git, rendered manifests,
  logs, and chat. The fixture intentionally omits DB wiring. Ensure image pull
  credentials, registry access, DB network reachability/TLS, and any required
  secrets are available; use NetworkPolicy/security boundaries where
  appropriate.
- **Resource/runtime limits:** set requests/limits, security context, and
  scheduling as appropriate. `activeDeadlineSeconds` and `ttlSecondsAfterFinished`
  are not security or data-recovery controls. If the runner needs a volume, its
  data is not rolled back by application/Helm rollback; plan for it.
- **Ownership/change control:** Git is the source of truth for the Argo path;
  direct cluster/DB changes can drift or bypass approval. Choose Argo or Helm
  as the active reconciliation path for a workload; do not run both blindly.
  Use pipeline/approval controls, audit logs, and a documented runner/DB
  operational runbook. The chart does not enforce approvals, secret access,
  image scanning, or migration safety. External operators/CRDs (External
  Secrets, Sealed Secrets, cert-manager, Gateway API, etc.) must be installed
  separately; the chart only renders CRs. See `resources.md` §§3–9.

## 6. Rollback and recovery

Helm/Argo rollback restores Kubernetes manifests to a prior revision; it is
not a database rollback. See [`gitops.md`](gitops.md) §6 for the tool-specific
flags and limits. Migration-specific consequences:

- Schema migrations are normally forward-only. Do not assume a migration tool's
  `down` path is safe or exists; if you use one, test it against representative
  data and know that it may not restore data dropped/overwritten. Prefer
  expand/migrate/contract and forward-fixes. Keep the previous app version
  compatible during the rollback window where possible.
- Back up / verify point-in-time recovery before destructive migrations, and
  test the restore path. PVC/volume data and external stores are not reverted
  by application rollback. Helm uninstall does not delete PVCs by default
  (`--delete-pvc` is intentional); Argo pruning can delete resources removed
  from Git when pruning is enabled. Protect data-bearing resources explicitly
  (`Prune=false`/resource-level protections; `Delete=false`/resource-policy
  keep where appropriate for your Argo version and app-delete semantics).
- Job evidence is not a backup: `ttlSecondsAfterFinished` can delete the Job,
  and logs may be ephemeral. Ship logs/migration records externally if you
  need post-failure forensics. A recreated Job can re-run; deleting a Job/pod
  mid-run is not a clean rollback and may leave partial work. For a running
  migration, follow your operational runbook (including the runner/DB session)
  rather than assuming deletion or chart rollback stops/reverses it cleanly.
- If a migration fails or is terminated: inspect Job/pod status and logs, the
  ledger/locks, and the actual schema/data; determine whether the run is
  partial. Prefer a forward-fix/repair or a tested restore. Use a down path
  only if tested and safe. For indexed jobs, inspect per-index results; a
  reindex may be safe while a schema migration is not. For schema+app changes,
  decide whether the app version is compatible with the current schema; a
  Kubernetes/Argo rollback may restore old code against a newer schema (or new
  code against an older schema only if the migration was reversed/forward-fixed).

A practical decision path:

| Situation | First checks | Likely action |
| --- | --- | --- |
| Migration failed before changes / clean no-op | Logs, ledger, schema version, locks | Repair/re-run deliberately if safe; do not blindly retry |
| Migration partial / ambiguous | Ledger, schema/data inspection, locks, backup status | Forward-fix or restore from backup; preserve evidence; do not assume rollback |
| App rolled back but schema is newer | App compatibility, schema version, feature flags | Keep forward-compatible schema; roll forward/fix app; do not force old app onto incompatible schema |
| Data corruption / destructive change | Backups/PITR, change scope, restore test | Restore/point-in-time recover; validate; forward-fix; post-incident review |

## 7. Verification and limits

Local checks used while preparing this page (no cluster, database, registry
write, or commit):

```bash
helm template demo . -f examples/database-migration/values.yaml --namespace demo
helm template demo . -f examples/job/values.yaml --namespace demo
./tests/run-tests.sh
```

Observed during preparation: the database-migration fixture renders one Job
with `completions: 1`, `parallelism: 1`, `backoffLimit: 0`, a 300s active
deadline, and 3600s TTL, using the placeholder image; `examples/job` renders
four Jobs, including an indexed Job with an init container and a
`manualSelector: true` Job. The chart templates contain no Helm/Argo hook
  annotations (users can add them through `extraObjects`); ordinary Jobs omit
  selectors, and Job `restartPolicy` defaults to `Never` unless set.

Not verified / not claimed: live Argo/Helm sync, upgrade, or rollback; live
cluster API admission; registry publication; migration execution against a real
database; runner idempotency/concurrency/partial-failure behavior; and
operator/controller behavior in your cluster. The offline chart gate and render
checks prove manifest structure and the fixture contracts, not database
correctness, exactly-once execution, or safe rollback. Use a disposable
database, failure/partial/concurrency tests, a backup/restore rehearsal, and
your release/rollback runbook for those claims. Substitute your chart path,
release name, namespace, verified image digest, and credentials mechanism for
the illustrative values.
