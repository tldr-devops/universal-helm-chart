#!/usr/bin/env bash
set -euo pipefail

CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

helm template demo "${CHART_DIR}" -f "${CHART_DIR}/examples/compose-migration/values.yaml" \
  --namespace demo-ns > "${TMP_DIR}/compose.yaml"
helm template demo "${CHART_DIR}" -f "${CHART_DIR}/examples/compose-migration/native/values.yaml" \
  --namespace demo-ns > "${TMP_DIR}/native.yaml"

python3 - "${TMP_DIR}/compose.yaml" "${TMP_DIR}/native.yaml" <<'PY'
import sys
import yaml

def load(path):
    result = {}
    for doc in yaml.safe_load_all(open(path, encoding="utf-8")):
        if doc is None:
            continue
        if not isinstance(doc, dict):
            raise SystemExit("render produced a non-object document")
        metadata = doc.get("metadata") or {}
        key = (doc.get("apiVersion", ""), doc.get("kind", ""), metadata.get("name", ""))
        if not all(key):
            raise SystemExit("render produced a resource without a complete identity")
        result[key] = doc
    return result

def differing_paths(left, right, prefix=""):
    if isinstance(left, dict) and isinstance(right, dict):
        paths = []
        for key in sorted(set(left) | set(right), key=str):
            path = f"{prefix}.{key}" if prefix else str(key)
            if key not in left or key not in right:
                paths.append(path)
            else:
                paths.extend(differing_paths(left[key], right[key], path))
        return paths
    if isinstance(left, list) and isinstance(right, list):
        if len(left) != len(right):
            return [f"{prefix}.length"]
        paths = []
        for i, (a, b) in enumerate(zip(left, right)):
            paths.extend(differing_paths(a, b, f"{prefix}.{i}"))
        return paths
    return [] if left == right else [prefix]

compose, native = map(load, sys.argv[1:])
failed = False
for key in sorted(set(compose) | set(native)):
    identity = "/".join(key)
    if key not in compose or key not in native:
        print(f"resource {identity}: missing from {'Compose' if key not in compose else 'native'} render")
        failed = True
        continue
    paths = differing_paths(compose[key], native[key])
    if paths:
        print(f"resource {identity}: differing fields: {', '.join(paths)}")
        failed = True
if failed:
    raise SystemExit(1)
print(f"Compose/native parity: {len(compose)} resources equivalent")
PY
