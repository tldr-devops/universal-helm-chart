# Disposable database migration Job

This example renders a single Kubernetes Job that invokes a migration runner
against the explicitly synthetic `ux023_disposable` schema and migration set
`example-v1`. It contains no database endpoint or credentials and is not a
working database connection. Use only a disposable database/schema populated
with synthetic data when adapting this example; never substitute production or
customer data for this demonstration.

## Image and credentials

`registry.example.invalid/replace-me/migration-runner:replace-with-version` is
an unmistakable placeholder, not a published image. Replace it with an
approved, version-pinned private artifact that contains `/migration/run` and
implements the illustrative arguments. Confirm the artifact's provenance and
pull access in your environment. Do not copy private registry credentials or
database credentials into values, this example, or rendered manifests. Configure
the required database connection through your established secret-injection
mechanism when adapting the example; this fixture intentionally omits that
environment-specific wiring.

## Idempotency and execution

The Job is intentionally serial (`completions: 1`, `parallelism: 1`) and has
`backoffLimit: 0`, so Kubernetes will not automatically retry a failed pod.
This does not make the migration idempotent, guarantee exactly-once execution,
or prevent a user or release workflow from creating another Job. The runner's
migration set must safely detect already-applied migrations and tolerate
re-entry, or the operator must inspect the database and Job outcome before
retrying. Do not assume a timed-out/failed Job left the schema unchanged.

The chart emits an ordinary Job, not a Helm hook. A normal release upgrade does
not rerun an unchanged completed Job; changing the Job pod template may cause
Kubernetes to reject an in-place Job update because that template is immutable.
For repeatable executions, manage a deliberately versioned Job name or use a
separate migration workflow that explicitly owns Job lifecycle. No particular
Helm pre/post-upgrade ordering or application rollout coordination is promised.

## Upgrade and rollback limits

Schema changes are external database effects and are not reverted by Helm
rollback or by deleting this Job. Prefer backward-compatible expand/migrate/
contract steps: deploy schema additions compatible with the old and new app,
run and verify the migration, then roll out code that depends on it; remove
obsolete schema only in a separately planned later step. Before upgrading,
verify the runner artifact, target disposable schema, migration history, and
recovery/restore procedure. If a migration fails partway, inspect its recorded
state and repair or forward-migrate deliberately; do not blindly rerun it or
expect chart rollback to undo data/schema changes.
