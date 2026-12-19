#!/usr/bin/env bash
# Quickstart smoke test: verify checkout/package lint, render parity, and archive policy.
# This does not install into a cluster; kind runtime install is separate and not locally verified.
#
# Usage:
#   ./tests/quickstart-smoke.sh           # runs both local and local-package render checks
#   ./tests/quickstart-smoke.sh local     # local checkout render only
#   ./tests/quickstart-smoke.sh package   # locally packaged chart render only (OCI-equivalent)
#   ./tests/quickstart-smoke.sh self-test # archive policy synthetic checks only
#
# Exit codes:
#   0 = both render products verified identical (or single mode OK)
#   1 = any render failure or structural difference
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TESTS_DIR="${CHART_DIR}/tests"
OUT_DIR="${TESTS_DIR}/.out/quickstart"
EXAMPLE_VALUES="${CHART_DIR}/examples/deployment/values.yaml"
RELEASE_NAME="quickstart-smoke"
NAMESPACE="quickstart-ns"
PINNED_VERSION="1.0.0"  # must match Chart.yaml version

mkdir -p "${OUT_DIR}"

render_local() {
  echo "==> [local] helm lint"
  helm lint "${CHART_DIR}" -f "${EXAMPLE_VALUES}" > "${OUT_DIR}/local.lint.log" 2>&1

  echo "==> [local] helm template"
  helm template "${RELEASE_NAME}" "${CHART_DIR}" \
    -f "${EXAMPLE_VALUES}" --namespace "${NAMESPACE}" > "${OUT_DIR}/local.yaml"
}

render_package() {
  echo "==> [package] helm package (local OCI-equivalent artifact)"
  helm package "${CHART_DIR}" --version "${PINNED_VERSION}" \
    --destination "${OUT_DIR}" > "${OUT_DIR}/package.log" 2>&1

  python3 "${TESTS_DIR}/check_chart_archive.py" --self-test

  # Find the packaged chart
  local pkg
  pkg=$(find "${OUT_DIR}" -maxdepth 1 -name "universal-app-${PINNED_VERSION}.tgz" | head -n1)
  if [ -z "${pkg}" ]; then
    echo "  FAIL [package]: package universal-app-${PINNED_VERSION}.tgz not found after packaging"
    return 1
  fi

  echo "==> [package] checking packaged file list"
  python3 "${TESTS_DIR}/check_chart_archive.py" "${pkg}"

  echo "==> [package] helm template from extracted package"
  tar -xzf "${pkg}" -C "${OUT_DIR}"
  helm template "${RELEASE_NAME}" "${OUT_DIR}/universal-app" \
    -f "${EXAMPLE_VALUES}" --namespace "${NAMESPACE}" > "${OUT_DIR}/package.yaml"
}

compare_renders() {
  echo "==> comparing render products"
  # Normalize: strip helm.sh/chart metadata and generation timestamps using Python
  local local_norm package_norm
  local_norm=$(mktemp)
  package_norm=$(mktemp)
  python3 - "${OUT_DIR}/local.yaml" "${local_norm}" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
for d in docs:
  meta = d.get('metadata', {})
  if 'annotations' in meta:
    meta['annotations'] = {k: v for k, v in meta['annotations'].items() if not k.startswith('helm.sh/chart')}
    if not meta['annotations']:
      del meta['annotations']
  if 'creationTimestamp' in meta:
    del meta['creationTimestamp']
  if 'labels' in meta:
    meta['labels'] = {k: v for k, v in meta['labels'].items() if not k.startswith('helm.sh/chart')}
    if not meta['labels']:
      del meta['labels']
docs.sort(key=lambda d: (d.get('kind', ''), d.get('metadata', {}).get('name', '')))
with open(sys.argv[2], 'w') as f:
  yaml.dump_all(docs, f, sort_keys=True)
PY
  python3 - "${OUT_DIR}/package.yaml" "${package_norm}" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
for d in docs:
  meta = d.get('metadata', {})
  if 'annotations' in meta:
    meta['annotations'] = {k: v for k, v in meta['annotations'].items() if not k.startswith('helm.sh/chart')}
    if not meta['annotations']:
      del meta['annotations']
  if 'creationTimestamp' in meta:
    del meta['creationTimestamp']
  if 'labels' in meta:
    meta['labels'] = {k: v for k, v in meta['labels'].items() if not k.startswith('helm.sh/chart')}
    if not meta['labels']:
      del meta['labels']
docs.sort(key=lambda d: (d.get('kind', ''), d.get('metadata', {}).get('name', '')))
with open(sys.argv[2], 'w') as f:
  yaml.dump_all(docs, f, sort_keys=True)
PY

  if diff -u "${local_norm}" "${package_norm}" > "${OUT_DIR}/diff.patch"; then
    echo "  OK: local checkout and locally packaged chart render products are structurally identical"
    rm -f "${local_norm}" "${package_norm}"
    return 0
  else
    echo "  FAIL: render products differ (details redacted)"
    rm -f "${local_norm}" "${package_norm}"
    return 1
  fi
}

verify_structure() {
  local file="$1"
  local label="$2"
  echo "==> [${label}] structural verification"
  python3 - "${file}" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if isinstance(d, dict)]
assert docs, f"{sys.argv[1]}: render produced zero documents"
kinds = [d.get('kind') for d in docs]
names = [d.get('metadata', {}).get('name') for d in docs]
assert 'Deployment' in kinds, "missing Deployment"
assert 'Service' in kinds, "missing Service"
deploy = next(d for d in docs if d.get('kind') == 'Deployment')
assert deploy['metadata']['name'] == 'quickstart-smoke-web', f"unexpected Deployment name: {deploy['metadata']['name']}"
container = deploy['spec']['template']['spec']['containers'][0]
assert container['image'] == 'docker.io/nginx/nginx-unprivileged@sha256:87cd6e890c9addbe788e5d6ca2eeef0d7eef4ae287a26ed8e7c0dce5e8e32087'
assert container['ports'][0]['containerPort'] == 8080, 'nginx-unprivileged listens on 8080'
assert container['readinessProbe']['httpGet']['port'] == 'http'
assert container['livenessProbe']['httpGet']['port'] == 'http'
svc = next(d for d in docs if d.get('kind') == 'Service')
assert svc['metadata']['name'] == 'quickstart-smoke-web', f"unexpected Service name: {svc['metadata']['name']}"
assert svc['spec']['ports'][0]['targetPort'] == 'http'
print(f"  OK: {sys.argv[1]} structure verified")
PY
}

main() {
  local mode="${1:-both}"
  case "${mode}" in
    self-test)
      python3 "${TESTS_DIR}/check_chart_archive.py" --self-test
      ;;
    local)
      render_local
      verify_structure "${OUT_DIR}/local.yaml" "local"
      ;;
    package)
      render_package
      verify_structure "${OUT_DIR}/package.yaml" "package"
      ;;
    both)
      render_local
      render_package
      verify_structure "${OUT_DIR}/local.yaml" "local"
      verify_structure "${OUT_DIR}/package.yaml" "package"
      compare_renders
      ;;
    *)
      echo "Usage: $0 {local|package|both}" >&2
      exit 2
      ;;
  esac
  echo "[quickstart-smoke] ALL PASSED"
}

main "$@"
