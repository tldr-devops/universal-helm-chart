#!/usr/bin/env bash
# Quality gate harness: helm lint + helm template + structural assertions
# for every discovered test fixture under examples/ (recursively) and
# tests/fixtures/ (recursively, if present).
#
# Fixture discovery is convention-based (tests/_discover_fixtures.py):
#   * a directory with values.yaml          -> single-file fixture
#   * a directory with values-base.yaml +
#     values-<name>.yaml (no values.yaml)   -> multifile overlay case
#                                             (base + one case per overlay)
#
# Every fixture gets a stable id = its relative path (single-file) or
# "<relpath>/<overlay>" (multifile), e.g. "examples/web-app" or
# "examples/same-app-overlays/dev". Subset args match against the stable id.
#
# Usage:
#   ./tests/run-tests.sh                                # all discovered fixtures
#   ./tests/run-tests.sh minimal                        # subset by stable id
#   ./tests/run-tests.sh examples/same-app-overlays/dev
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_DIR="${CHART_DIR}/tests"
OUT_DIR="${TESTS_DIR}/.out"
DISCOVER="${TESTS_DIR}/_discover_fixtures.py"

echo "==> semantic checks self-test"
python3 "${TESTS_DIR}/semantic_checks.py" --self-test
echo "==> custom-resource API version regression"
python3 "${TESTS_DIR}/crd_api_versions.py"

mkdir -p "${OUT_DIR}"

SUBSET=("$@")

# Discover fixtures as JSON, then flatten to TSV lines:
#   id \x1f base64(values newline-joined) \x1f base64(checks) \x1f renderFailureMessage
# base64 keeps multi-value lists and paths free of field-delimiter collisions.
export FIXTURES_FILE="${OUT_DIR}/fixtures.json"
python3 "${DISCOVER}" > "${FIXTURES_FILE}"

mapfile -t LINES < <(python3 - "${SUBSET[@]+"${SUBSET[@]}"}" <<'PY'
import base64, json, os, sys, yaml
path = os.environ["FIXTURES_FILE"]
subset = sys.argv[1:]
with open(path) as fh:
    fixtures = json.load(fh)

def matches(fid):
    if not subset:
        return True
    return any(
        s == fid or fid == "examples/" + s or fid.endswith("/" + s) or s in fid
        for s in subset
    )

lines = []
for f in fixtures:
    fid = f["id"]
    if not matches(fid):
        continue
    vals_b64 = base64.b64encode("\n".join(f["values"]).encode()).decode()
    checks = f.get("checks") or ""
    checks_b64 = base64.b64encode(checks.encode()).decode()
    neg = ""
    if checks:
        try:
            doc = yaml.safe_load(open(checks, encoding="utf-8")) or {}
            neg = doc.get("renderFailureMessage") or ""
            if not isinstance(neg, str):
                neg = ""
        except Exception:
            neg = ""
    lines.append(f"{fid}\x1f{vals_b64}\x1f{checks_b64}\x1f{neg}")
if lines:
    print("\n".join(lines))
PY
)

if [ "${#LINES[@]}" -eq 0 ]; then
  if [ "${#SUBSET[@]}" -gt 0 ]; then
    echo "[run-tests] no fixtures matched subset '${SUBSET[*]}'"
  else
    echo "[run-tests] no fixtures discovered"
  fi
  echo "[run-tests] OK"
  exit 0
fi

FAILED=0
PASSED=0
TOTAL=0

for line in "${LINES[@]}"; do
  IFS=$'\x1f' read -r fid values_b64 checks_b64 neg <<< "$line"
  TOTAL=$((TOTAL + 1))
  safe=$(printf '%s' "${fid}" | tr '/' '__')

  mapfile -t VALUE_FILES < <(printf '%s' "${values_b64}" | base64 -d)
  checks=$(printf '%s' "${checks_b64}" | base64 -d)

  LINT_ARGS=()
  for vf in "${VALUE_FILES[@]}"; do
    LINT_ARGS+=(-f "${vf}")
  done

  if [ -z "${neg}" ]; then
    echo "==> [${fid}] helm lint"
    if ! helm lint "${CHART_DIR}" "${LINT_ARGS[@]}" > "${OUT_DIR}/${safe}.lint.log" 2>&1; then
      cat "${OUT_DIR}/${safe}.lint.log"
      FAILED=1
      echo "  FAIL [${fid}]: helm lint failed"
      continue
    fi
  fi

  echo "==> [${fid}] helm template"
  rc=0
  helm template "demo" "${CHART_DIR}" "${LINT_ARGS[@]}" \
    --namespace demo-ns > "${OUT_DIR}/${safe}.yaml" 2> "${OUT_DIR}/${safe}.render.log" || rc=$?

  if [ -n "${neg}" ]; then
    # Negative fixture: render must fail with the pinned message.
    if [ "${rc}" -eq 0 ]; then
      echo "  FAIL [${fid}]: expected render failure containing '${neg}', but render succeeded"
      FAILED=1
      continue
    fi
    if ! grep -qF "${neg}" "${OUT_DIR}/${safe}.render.log"; then
      echo "  FAIL [${fid}]: expected failure message '${neg}' not found in:"
      cat "${OUT_DIR}/${safe}.render.log"
      FAILED=1
      continue
    fi
    PASSED=$((PASSED + 1))
    echo "  OK [${fid}]: failed as expected ('${neg}')"
    continue
  fi

  if [ "${rc}" -ne 0 ]; then
    cat "${OUT_DIR}/${safe}.render.log"
    FAILED=1
    echo "  FAIL [${fid}]: helm template failed (exit ${rc})"
    continue
  fi

  echo "==> [${fid}] semantic checks"
  if ! python3 "${TESTS_DIR}/semantic_checks.py" --example "${fid}" \
      --rendered "${OUT_DIR}/${safe}.yaml"; then
    FAILED=1
    echo "  FAIL [${fid}]: semantic checks failed"
    continue
  fi

  if [ -n "${checks}" ]; then
    echo "==> [${fid}] assertions"
    if ! python3 "${TESTS_DIR}/checks.py" --example "${fid}" \
        --rendered "${OUT_DIR}/${safe}.yaml" --checks "${checks}"; then
      FAILED=1
      echo "  FAIL [${fid}]: checks.py assertions failed"
      continue
    fi
  else
    python3 - "${OUT_DIR}/${safe}.yaml" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
assert docs, "render produced zero documents"
print(f"[checks] docs={len(docs)} parsed OK")
PY
  fi

  PASSED=$((PASSED + 1))
  echo "  OK [${fid}]"
done

if [ "${FAILED}" -ne 0 ]; then
  echo "[run-tests] FAILURES DETECTED (${PASSED}/${TOTAL} passed)"
  exit 1
fi
echo "[run-tests] ALL PASSED (${PASSED}/${TOTAL})"
