# AGENTS.md

Rules for humans and agents modifying this chart.

## Layout

- `Chart.yaml` / `values.yaml` / `values.schema.json` — chart identity, documented defaults, public API validation.
- `templates/_*.tpl` — helper libraries only (never rendered directly):
  `_helpers` naming/labels · `_validation` rules · `_normalize` images/env/ports/containers ·
  `_podspec` pod assembly · `_workload` workload builders + overrides · `_references` ref/name resolution (incl. `serviceLookup` service backends) ·
  `_storage` volumes/mounts/PVC shorthand · `_core` services/PVC spec/checksums/gates · `_routes` Gateway API · `_compose` Compose frontend · `_merge` release patches.
- `templates/<group>/<kind>.yaml` — thin orchestration layers; keep field logic in helpers.
- `examples/<name>/values.yaml` (+ optional `checks.yaml`) — executable documentation; every example must render and pass assertions.
- `tests/run-tests.sh`, `tests/checks.py` — the quality gate.

## Invariants

1. Naming: `<prefix>-<app>[-<logical>]`; prefix = release name unless overridden. Register every generated name in `uchart.checkNameCollisions`.
2. Selectors use ONLY stable labels (`app.kubernetes.io/name` + `/instance`) and never change.
3. Presence-enables; no `enabled:` flags for named maps.
4. `ref` = chart-managed logical resource, `name` = literal. All resolution goes through `_references.tpl`/merged accessors (`uchart.allApps`, `uchart.getAppCfg`, `uchart.allConfigMaps`) so compose-derived apps behave identically.
5. No plaintext secret generation anywhere. Cluster-scoped kinds require `uchart.requireClusterScope`.
6. Lists replace on merge; document any place this matters to users.
7. After a literal `---` separator in a template file there must be NO dash-trimmed actions before the emitted content (they glue the separator to the document and break lint).
8. Multi-line list fragments embed via flush-left builders + `"- %s"` dash-prefix pattern with per-line re-indent; never uniform nindent of glued text.

## Quality gate

Run before every commit:

```console
./tests/run-tests.sh          # helm lint + helm template + assertions over all examples
```

CI runs the same gate on every push/PR (`.github/workflows/ci.yml`). Releases are tag-driven: `Chart.yaml version:` must equal the pushed `vX.Y.Z` tag; `.github/workflows/release.yml` re-runs the gate, packages and publishes to `ghcr.io/<owner>/charts` (OCI) and attaches the `.tgz` to a GitHub Release.

Every new feature ships with: at least one positive example asserting rendered fields, one negative example pinning its validation message (`renderFailureMessage`), and updates to `docs/values.md` when the values surface changes.
