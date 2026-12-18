#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "$ROOT/.check-prereqs.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
printf '%s\n' '[{"group":"apps","version":"v1","kind":"Deployment"}]' > "$TMP/inventory.json"
cat > "$TMP/kubectl" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${KUBECTL_CALLS:?}"
case "$*" in
  *"version -o json"*)
    case "${MODE:-served}" in
      versionunauthorized) printf 'Unauthorized: confidential payload\n' >&2; exit 1 ;;
      versionforbidden) printf 'Forbidden: confidential payload\n' >&2; exit 1 ;;
      versionmalformed) printf '%s\n' '{malformed confidential payload}' ;;
      *) printf '%s\n' "{\"serverVersion\":{\"gitVersion\":\"${KUBE_VERSION:-v1.29.2}\"}}" ;;
    esac ;;
  *"get --raw /apis/apps/v1")
    case "${MODE:-served}" in
      served) printf '%s\n' '{"resources":[{"kind":"Deployment"}]}' ;;
      kindmissing) printf '%s\n' '{"resources":[{"kind":"StatefulSet"}]}' ;;
      missing) printf '%s\n' '{"resources":[]}' ;;
      denied) printf 'Unauthorized: confidential payload\n' >&2; exit 1 ;;
      unreachable) exit 1 ;;
      malformed) printf '%s\n' '{"resources":[null]}' ;;
    esac ;;
  *"get --raw /api/v1") printf '%s\n' '{"resources":[{"kind":"ConfigMap"}]}' ;;
  *"get --raw /api") printf '%s\n' '{"versions":["v1"]}' ;;
  *"get --raw /apis")
    case "${MODE:-served}" in
      served|kindmissing|badgvk) printf '%s\n' '{"groups":[{"name":"apps","versions":[{"groupVersion":"apps/v1"}]}]}' ;;
      missing) printf '%s\n' '{"groups":[]}' ;;
      denied) printf 'Forbidden: confidential payload\n' >&2; exit 1 ;;
      unreachable) exit 1 ;;
      malformed) printf '%s\n' '{"groups":[{"versions":[null]}]}' ;;
    esac ;;
  esac
SH
chmod +x "$TMP/kubectl"
export KUBECTL_CALLS="$TMP/kubectl.calls"
CHECK=(python3 "$ROOT/tools/check-prereqs.py" --chart "$ROOT" --context fixture --inventory "$TMP/inventory.json" --kubectl "$TMP/kubectl")
"${CHECK[@]}" > "$TMP/pass" || { cat "$TMP/pass"; exit 1; }
grep -q '^PASS:' "$TMP/pass"
for mode in versionunauthorized versionforbidden; do
  MODE="$mode"; export MODE
  if "${CHECK[@]}" > "$TMP/$mode" 2>&1; then exit 1; fi
  grep -q '^FORBIDDEN: target version query failed (details suppressed)$' "$TMP/$mode"
  if grep -q 'confidential payload' "$TMP/$mode"; then exit 1; fi
done
MODE=versionmalformed; export MODE
if "${CHECK[@]}" > "$TMP/versionmalformed" 2>&1; then exit 1; fi
grep -q '^UNREACHABLE: target returned an unrecognized Kubernetes version$' "$TMP/versionmalformed"
if grep -q 'confidential payload' "$TMP/versionmalformed"; then exit 1; fi
if python3 "$ROOT/tools/check-prereqs.py" --chart "$ROOT" --context fixture --inventory "$TMP/inventory.json" --kubectl "$TMP/nonexistent-kubectl" > "$TMP/no-kubectl" 2>&1; then exit 1; fi
grep -q '^UNREACHABLE: kubectl unavailable$' "$TMP/no-kubectl"
if grep -q 'No such file\|nonexistent-kubectl' "$TMP/no-kubectl"; then exit 1; fi
: > "$KUBECTL_CALLS"
if python3 "$ROOT/tools/check-prereqs.py" --chart "$ROOT" --inventory "$TMP/inventory.json" --kubectl "$TMP/kubectl" > "$TMP/no-context" 2>&1; then exit 1; fi
grep -q -- '--context' "$TMP/no-context"
if [ -s "$KUBECTL_CALLS" ]; then exit 1; fi
MODE=missing; export MODE
if "${CHECK[@]}" > "$TMP/missing"; then exit 1; fi
grep -q '^MISSING API: apps/v1, kind=Deployment$' "$TMP/missing"
MODE=kindmissing
if "${CHECK[@]}" > "$TMP/kindmissing"; then exit 1; fi
grep -q '^MISSING API: apps/v1, kind=Deployment$' "$TMP/kindmissing"
MODE=denied
if "${CHECK[@]}" > "$TMP/denied"; then exit 1; fi
grep -q '^FORBIDDEN:' "$TMP/denied"
if grep -q 'confidential payload' "$TMP/denied"; then exit 1; fi
MODE=unreachable
if "${CHECK[@]}" > "$TMP/unreachable"; then exit 1; fi
grep -q '^UNREACHABLE:' "$TMP/unreachable"
MODE=malformed
if "${CHECK[@]}" > "$TMP/malformed"; then exit 1; fi
grep -q '^UNREACHABLE: invalid target discovery response' "$TMP/malformed"
unset MODE
KUBE_VERSION=v1.24.99; export KUBE_VERSION
if "${CHECK[@]}" > "$TMP/low"; then exit 1; fi
grep -q '^INCOMPATIBLE:' "$TMP/low"
KUBE_VERSION=v1.25.0-alpha.1
"${CHECK[@]}" > "$TMP/prerelease"
grep -q '^PASS:' "$TMP/prerelease"
printf '%s\n' '[{"group":"","version":"v1","kind":"ConfigMap"}]' > "$TMP/inventory.json"
"${CHECK[@]}" > "$TMP/core"
grep -q '^PASS:' "$TMP/core"
printf '%s\n' '[{"group":"apiextensions.k8s.io","version":"v1","kind":"CustomResourceDefinition"}]' > "$TMP/inventory.json"
if "${CHECK[@]}" > "$TMP/crd"; then exit 1; fi
grep -q 'MISSING API:' "$TMP/crd"
printf '%s\n' '[{"group":"apps","version":"v1","kind":"Deployment"}]' > "$TMP/inventory.json"
unset KUBE_VERSION
mkdir "$TMP/chart"
printf 'apiVersion: v2\nname: fixture\nversion: 1.0.0\nkubeVersion: "^1.25.0 || >=1.28.0"\n' > "$TMP/chart/Chart.yaml"
if python3 "$ROOT/tools/check-prereqs.py" --chart "$TMP/chart" --context fixture --inventory "$TMP/inventory.json" --kubectl "$TMP/kubectl" > "$TMP/unsupported" 2>&1; then exit 1; fi
grep -q 'unsupported chart kubeVersion constraint' "$TMP/unsupported"
echo 'check-prereqs tests passed'
