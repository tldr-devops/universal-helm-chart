#!/usr/bin/env bash
# Convenience entrypoints for the chart quality gates.
set -euo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

lint() {
  helm lint "${CHART_DIR}"
}

test_all() {
  "${CHART_DIR}/tests/run-tests.sh"
}

case "${1:-help}" in
  lint) lint ;;
  test) shift; test_all "$@" ;;
  *) echo "usage: make.sh {lint|test [example...]}"; exit 2 ;;
esac
