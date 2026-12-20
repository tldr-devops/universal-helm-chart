#!/usr/bin/env bash
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOC="${CHART_DIR}/docs/registry.md"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

[[ -s "${DOC}" ]] || fail "docs/registry.md is missing or empty"
command -v helm >/dev/null 2>&1 || fail "helm is required to inspect registry login help"

# Inspect local CLI help only; never perform a registry login or network request.
login_help="$(helm registry login --help 2>&1)" || fail "helm registry login --help failed"
[[ "${login_help}" == *"--password-stdin"* ]] || fail "installed Helm does not document --password-stdin"

required_text=(
  'oci://ghcr.io/tldr-devops/charts/universal-app'
  'helm show chart oci://ghcr.io/tldr-devops/charts/universal-app --version 1.1.0'
  'read -rsp'
  'printf '\''%s'\'' "$GHCR_TOKEN" | helm registry login ghcr.io'
  '--username YOUR_GITHUB_USERNAME --password-stdin'
  'anonymous pulls of public container packages'
  'If this'
  'Helm pulls do not require login.'
  'If it is private'
  'public pulls may be anonymous'
  'Local private pulls use the PAT procedure above'
  'Registry access was not tested as part of this'
)
for text in "${required_text[@]}"; do
  if ! grep -Fq -- "${text}" "${DOC}"; then
    fail "docs/registry.md does not contain required text: ${text}"
  fi
done

# `helm registry list` is not a supported Helm command; access checks must use
# a chart-specific command with an explicit version, as required above.
if grep -Fq -- 'helm registry list' "${DOC}"; then
  fail "docs/registry.md must not instruct helm registry list"
fi

# Reject plausible literal credential examples (including common token prefixes).
if grep -Eiq '(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|\b[A-Fa-f0-9]{40}\b)' "${DOC}"; then
  fail "docs/registry.md contains a token-like literal"
fi

printf 'PASS: Helm help and registry documentation checks passed.\n'
printf 'Auth was not live-tested.\n'
