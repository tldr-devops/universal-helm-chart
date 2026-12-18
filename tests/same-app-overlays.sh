#!/usr/bin/env bash
# Same-app overlays test runner
# Tests base + dev, base + staging, base + prod combinations
# Validates stable identities/selectors, map merge/list replacement, config/resources/HTTPRoute/CronJob

set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_DIR="${CHART_DIR}/tests"
OUT_DIR="${TESTS_DIR}/.out/same-app-overlays"

mkdir -p "${OUT_DIR}"

# Test combinations: base + overlay
declare -A COMBINATIONS=(
  ["base"]="examples/same-app-overlays/values-base.yaml examples/same-app-overlays/checks-base.yaml"
  ["dev"]="examples/same-app-overlays/values-base.yaml examples/same-app-overlays/values-dev.yaml examples/same-app-overlays/checks-dev.yaml"
  ["staging"]="examples/same-app-overlays/values-base.yaml examples/same-app-overlays/values-staging.yaml examples/same-app-overlays/checks-staging.yaml"
  ["prod"]="examples/same-app-overlays/values-base.yaml examples/same-app-overlays/values-prod.yaml examples/same-app-overlays/checks-prod.yaml"
)

FAILED=0

for combo in base dev staging prod; do
  IFS=' ' read -ra FILES <<< "${COMBINATIONS[$combo]}"
  VALUES_FILES=("${FILES[@]:0:${#FILES[@]}-1}")
  CHECKS_FILE="${FILES[-1]}"

  echo "==> [same-app-overlays/${combo}] helm lint"
  # Build -f args for lint
  LINT_ARGS=()
  for vf in "${VALUES_FILES[@]}"; do
    LINT_ARGS+=(-f "${CHART_DIR}/${vf}")
  done

  if ! helm lint "${CHART_DIR}" "${LINT_ARGS[@]}" > "${OUT_DIR}/${combo}.lint.log" 2>&1; then
    cat "${OUT_DIR}/${combo}.lint.log"
    FAILED=1
    continue
  fi

  echo "==> [same-app-overlays/${combo}] helm template"
  TEMPLATE_ARGS=("${LINT_ARGS[@]}")
  rc=0
  helm template "demo" "${CHART_DIR}" "${TEMPLATE_ARGS[@]}" \
    --namespace demo-ns > "${OUT_DIR}/${combo}.yaml" 2> "${OUT_DIR}/${combo}.render.log" || rc=$?

  if [ "${rc}" -ne 0 ]; then
    cat "${OUT_DIR}/${combo}.render.log"
    FAILED=1
    continue
  fi

  echo "==> [same-app-overlays/${combo}] assertions"
  if ! python3 "${TESTS_DIR}/checks.py" --example "same-app-overlays/${combo}" \
      --rendered "${OUT_DIR}/${combo}.yaml" --checks "${CHART_DIR}/${CHECKS_FILE}"; then
    FAILED=1
    continue
  fi

  echo "  OK [same-app-overlays/${combo}]"
done

# Additional verification: check that resource names are stable across overlays
echo "==> [same-app-overlays] verifying stable identities across overlays"
for kind in Deployment Service ConfigMap PersistentVolumeClaim HTTPRoute PodDisruptionBudget NetworkPolicy CronJob; do
  base_name=$(grep -E "^kind: ${kind}$" -A 15 "${OUT_DIR}/base.yaml" | grep "^  name:" | head -1 | sed 's/.*name: *//' || true)
  dev_name=$(grep -E "^kind: ${kind}$" -A 15 "${OUT_DIR}/dev.yaml" | grep "^  name:" | head -1 | sed 's/.*name: *//' || true)
  staging_name=$(grep -E "^kind: ${kind}$" -A 15 "${OUT_DIR}/staging.yaml" | grep "^  name:" | head -1 | sed 's/.*name: *//' || true)
  prod_name=$(grep -E "^kind: ${kind}$" -A 15 "${OUT_DIR}/prod.yaml" | grep "^  name:" | head -1 | sed 's/.*name: *//' || true)

  # Only check stability for kinds that exist in all overlays (PDB is disabled in dev)
  names=()
  [ -n "${base_name}" ] && names+=("${base_name}")
  [ -n "${dev_name}" ] && names+=("${dev_name}")
  [ -n "${staging_name}" ] && names+=("${staging_name}")
  [ -n "${prod_name}" ] && names+=("${prod_name}")

  # All non-empty names should be equal
  first_name="${names[0]}"
  stable=true
  for n in "${names[@]}"; do
    if [ "${n}" != "${first_name}" ]; then
      stable=false
      break
    fi
  done

  if [ "${stable}" = "true" ] && [ -n "${first_name}" ]; then
    echo "  OK: ${kind} name stable: ${first_name}"
  elif [ -z "${first_name}" ]; then
    echo "  SKIP: ${kind} not present in any overlay"
  else
    echo "  FAIL: ${kind} name differs across overlays: base=${base_name} dev=${dev_name} staging=${staging_name} prod=${prod_name}"
    FAILED=1
  fi
done

# Verify selector labels are stable
echo "==> [same-app-overlays] verifying stable selectors across overlays"
for overlay in base dev staging prod; do
  selector_name=$(grep -A 5 "selector:" "${OUT_DIR}/${overlay}.yaml" | grep "app.kubernetes.io/name:" | head -1 | sed 's/.*: *//' | sed 's/"//g')
  selector_instance=$(grep -A 5 "selector:" "${OUT_DIR}/${overlay}.yaml" | grep "app.kubernetes.io/instance:" | head -1 | sed 's/.*: *//' | sed 's/"//g')

  if [ "${selector_name}" != "web" ] || [ "${selector_instance}" != "demo" ]; then
    echo "  FAIL [${overlay}]: selector labels not stable: name=${selector_name} instance=${selector_instance}"
    FAILED=1
  else
    echo "  OK [${overlay}]: selector labels stable (name=web, instance=demo)"
  fi
done

# Verify list replacement behavior (hostnames in HTTPRoute)
echo "==> [same-app-overlays] verifying list replacement semantics"
base_hostnames=$(grep -A 10 "hostnames:" "${OUT_DIR}/base.yaml" | grep -E "    - [a-z]" | grep -v "name:" | wc -l)
dev_hostnames=$(grep -A 10 "hostnames:" "${OUT_DIR}/dev.yaml" | grep -E "    - [a-z]" | grep -v "name:" | wc -l)
staging_hostnames=$(grep -A 10 "hostnames:" "${OUT_DIR}/staging.yaml" | grep -E "    - [a-z]" | grep -v "name:" | wc -l)
prod_hostnames=$(grep -A 10 "hostnames:" "${OUT_DIR}/prod.yaml" | grep -E "    - [a-z]" | grep -v "name:" | wc -l)

# base: 1, dev: 1, staging: 1, prod: 2
if [ "${base_hostnames}" -ne 1 ] || [ "${dev_hostnames}" -ne 1 ] || [ "${staging_hostnames}" -ne 1 ] || [ "${prod_hostnames}" -ne 2 ]; then
  echo "  FAIL: hostnames list replacement not working correctly: base=${base_hostnames} dev=${dev_hostnames} staging=${staging_hostnames} prod=${prod_hostnames}"
  FAILED=1
else
  echo "  OK: hostnames list replacement works (base=1, dev=1, staging=1, prod=2)"
fi

# Verify map merge behavior (env vars for main web container)
echo "==> [same-app-overlays] verifying map merge semantics"
# Find the web container's env section (after "      - env:" and before next container)
base_env_count=$(awk '/      - env:/{flag=1} flag && /        - name: /{count++} flag && /^      - name: / && !/        - name: /{flag=0} END{print count+0}' "${OUT_DIR}/base.yaml")
dev_env_count=$(awk '/      - env:/{flag=1} flag && /        - name: /{count++} flag && /^      - name: / && !/        - name: /{flag=0} END{print count+0}' "${OUT_DIR}/dev.yaml")
staging_env_count=$(awk '/      - env:/{flag=1} flag && /        - name: /{count++} flag && /^      - name: / && !/        - name: /{flag=0} END{print count+0}' "${OUT_DIR}/staging.yaml")
prod_env_count=$(awk '/      - env:/{flag=1} flag && /        - name: /{count++} flag && /^      - name: / && !/        - name: /{flag=0} END{print count+0}' "${OUT_DIR}/prod.yaml")

# base: 3 (APP_MODE, FEATURE_FLAGS, LOG_LEVEL), dev: 4 (APP_MODE, DEBUG, FEATURE_FLAGS, LOG_LEVEL),
# staging: 3 (APP_MODE, FEATURE_FLAGS, LOG_LEVEL), prod: 3 (APP_MODE, FEATURE_FLAGS, LOG_LEVEL)
if [ "${base_env_count}" -ne 3 ] || [ "${dev_env_count}" -ne 4 ] || [ "${staging_env_count}" -ne 3 ] || [ "${prod_env_count}" -ne 3 ]; then
  echo "  FAIL: env map merge not working correctly: base=${base_env_count} dev=${dev_env_count} staging=${staging_env_count} prod=${prod_env_count}"
  FAILED=1
else
  echo "  OK: env map merge works (base=3, dev=4, staging=3, prod=3)"
fi

if [ "${FAILED}" -ne 0 ]; then
  echo "[same-app-overlays] FAILURES DETECTED"
  exit 1
fi

echo "[same-app-overlays] ALL PASSED"
