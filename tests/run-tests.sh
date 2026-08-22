#!/usr/bin/env bash
# Quality gate harness: helm lint + helm template + structural assertions
# for every example under examples/<name>/ (values.yaml [+ checks.yaml]).
#
# Usage:
#   ./tests/run-tests.sh                 # all examples
#   ./tests/run-tests.sh minimal web-app # subset by example name
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_DIR="${CHART_DIR}/tests"
OUT_DIR="${TESTS_DIR}/.out"

mkdir -p "${OUT_DIR}"

mapfile -t EXAMPLES < <(
  if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; else
    for d in "${CHART_DIR}"/examples/*/; do basename "${d%/}"; done
  fi
)

if [ ! -d "${CHART_DIR}/examples" ] || [ -z "$(ls -A "${CHART_DIR}/examples" 2>/dev/null)" ]; then
  echo "[run-tests] no examples yet — smoke-render chart with empty values"
  helm lint "${CHART_DIR}"
  helm template smoke "${CHART_DIR}" > "${OUT_DIR}/smoke.yaml"
  echo "[run-tests] OK"
  exit 0
fi

FAILED=0
for name in "${EXAMPLES[@]}"; do
  dir="${CHART_DIR}/examples/${name}"
  values="${dir}/values.yaml"
  [ -f "${values}" ] || { echo "skip ${name}: no values.yaml"; continue; }

  checks="${dir}/checks.yaml"
  must_fail=""
  if [ -f "${checks}" ]; then
    must_fail=$(python3 -c "import yaml;d=yaml.safe_load(open('${checks}')) or {};print(d.get('renderFailureMessage','') or '')")
  fi

  if [ -z "${must_fail}" ]; then
    echo "==> [${name}] helm lint"
    if ! helm lint "${CHART_DIR}" -f "${values}" > "${OUT_DIR}/${name}.lint.log" 2>&1; then
      cat "${OUT_DIR}/${name}.lint.log"
      FAILED=1
      continue
    fi
  fi

  echo "==> [${name}] helm template"
  rc=0
  helm template "demo" "${CHART_DIR}" -f "${values}" \
    --namespace demo-ns > "${OUT_DIR}/${name}.yaml" 2> "${OUT_DIR}/${name}.render.log" || rc=$?

  if [ -n "${must_fail}" ]; then
    if [ "${rc}" -eq 0 ]; then
      echo "  FAIL [${name}]: expected render failure containing '${must_fail}', but render succeeded"
      FAILED=1
      continue
    fi
    if ! grep -qF "${must_fail}" "${OUT_DIR}/${name}.render.log"; then
      echo "  FAIL [${name}]: expected failure message '${must_fail}' not found in:"
      cat "${OUT_DIR}/${name}.render.log"
      FAILED=1
      continue
    fi
    echo "  OK [${name}]: failed as expected ('${must_fail}')"
    continue
  fi

  if [ "${rc}" -ne 0 ]; then
    cat "${OUT_DIR}/${name}.render.log"
    FAILED=1
    continue
  fi

  if [ -f "${checks}" ]; then
    echo "==> [${name}] assertions"
    if ! python3 "${TESTS_DIR}/checks.py" --example "${name}" \
        --rendered "${OUT_DIR}/${name}.yaml" --checks "${checks}"; then
      FAILED=1
      continue
    fi
  else
    python3 - "${OUT_DIR}/${name}.yaml" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
assert docs, "render produced zero documents"
print(f"[checks] docs={len(docs)} parsed OK")
PY
  fi
done

if [ "${FAILED}" -ne 0 ]; then
  echo "[run-tests] FAILURES DETECTED"
  exit 1
fi
echo "[run-tests] ALL PASSED"
