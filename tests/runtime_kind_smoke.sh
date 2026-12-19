#!/usr/bin/env bash
# Exercise install, upgrade, rollback, and cleanup against the job-local kind
# cluster managed by the api-dry-run job's DinD service.
set -Eeuo pipefail

CHART_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
EXAMPLE_VALUES="${CHART_DIR}/examples/deployment/values.yaml"
KUBECONFIG="/tmp/universal-helm-chart-api-dry-run/kubeconfig"
DIND_CONTAINER_ID="${DIND_CONTAINER_ID:-}"
DIND_VALIDATED=false
REMOTE_DIR_CREATED=false
NAMESPACE_CREATED=false
LOCAL_TMP=""
REMOTE_DIR=""
RELEASE_NAME=""
NAMESPACE=""

stage_file() {
  local source="$1" destination="$2"
  if ! docker exec -i "${DIND_CONTAINER_ID}" tee -- "${destination}" <"${source}" >/dev/null; then
    return 1
  fi
}

stage_files() {
  local source destination
  (( $# % 2 == 0 )) || return 1
  while (( $# )); do
    source="$1" destination="$2"
    shift 2
    if ! stage_file "${source}" "${REMOTE_DIR}/${destination}"; then
      return 1
    fi
  done
}

create_remote_dir() {
  if ! docker exec "${DIND_CONTAINER_ID}" mkdir "${REMOTE_DIR}"; then
    return 1
  fi
  REMOTE_DIR_CREATED=true
}

if [[ "${RUNTIME_KIND_SMOKE_STAGE_SELF_TEST:-}" == true ]]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf -- "${tmp}"' EXIT
  REMOTE_DIR="${tmp}/remote"
  DIND_CONTAINER_ID='fake-container'
  printf '\000\377binary-helm\n' >"${tmp}/helm-3.19.0-linux-amd64"
  printf 'chart-package-bytes\000\377\n' >"${tmp}/universal-app-1.0.0.tgz"
  printf 'fixture-values\n' >"${tmp}/deployment-values.yaml"
  printf 'replicas-one\n' >"${tmp}/deployment-replicas-one.yaml"
  printf 'replicas-two\n' >"${tmp}/deployment-replicas-two.yaml"
  mkdir -- "${REMOTE_DIR}"
  docker() {
    [[ "$1" == exec ]] || return 90
    shift
    if [[ "$1" == -i ]]; then shift; fi
    [[ "$1" == fake-container ]] || return 90
    shift
    if [[ "$1" == mkdir ]]; then shift; command mkdir -- "$@"; return; fi
    if [[ "$1" == tee && "$2" == -- ]]; then
      shift 2
      command tee -- "$@"
    else
      return 91
    fi
  }
  if create_remote_dir 2>/dev/null; then exit 92; fi
  # The failed mkdir must not claim ownership of a pre-existing directory.
  [[ "${REMOTE_DIR_CREATED}" == false ]] || exit 92
  rmdir -- "${REMOTE_DIR}"
  create_remote_dir
  stage_files \
    "${tmp}/helm-3.19.0-linux-amd64" helm \
    "${tmp}/universal-app-1.0.0.tgz" chart.tgz \
    "${tmp}/deployment-values.yaml" values.yaml \
    "${tmp}/deployment-replicas-one.yaml" replicas-one.yaml \
    "${tmp}/deployment-replicas-two.yaml" replicas-two.yaml
  for mapping in \
    'helm:helm-3.19.0-linux-amd64' \
    'chart.tgz:universal-app-1.0.0.tgz' \
    'values.yaml:deployment-values.yaml' \
    'replicas-one.yaml:deployment-replicas-one.yaml' \
    'replicas-two.yaml:deployment-replicas-two.yaml'; do
    destination="${mapping%%:*}"
    source="${mapping#*:}"
    cmp -s "${tmp}/${source}" "${REMOTE_DIR}/${destination}" || exit 93
  done
  docker() { return 94; }
  if stage_files "${tmp}/universal-app-1.0.0.tgz" chart.tgz 2>/dev/null; then exit 95; fi
  printf '[runtime-kind-smoke-stage-regression] conflict, mappings, integrity, and write failure PASS\n'
  exit 0
fi

on_error() {
  local status="$?"
  local line="$1"
  printf '[runtime-kind-smoke] command failed at line %s (exit %s)\n' "${line}" "${status}" >&2
  return "${status}"
}
trap 'on_error "${LINENO}"' ERR

die() {
  printf '[runtime-kind-smoke] FAIL: %s\n' "$1" >&2
  exit 1
}

kubectl_in_dind() {
  docker exec "${DIND_CONTAINER_ID}" /usr/local/bin/kubectl \
    --kubeconfig "${KUBECONFIG}" "$@"
}

helm_in_dind() {
  docker exec "${DIND_CONTAINER_ID}" "${REMOTE_DIR}/helm" \
    --kubeconfig "${KUBECONFIG}" "$@"
}

safe_reason() {
  case "$1" in
    ""|None) printf 'none' ;;
    ContainerCreating|CrashLoopBackOff|ErrImagePull|ImagePullBackOff|CreateContainerConfigError|CreateContainerError|RunContainerError|InvalidImageName|PodInitializing|Error|Completed|OOMKilled|StartError|CreateContainerError|Preempted|Evicted|Unschedulable|SchedulingGated|OutOfcpu|OutOfmemory|Unknown) printf '%s' "$1" ;;
    *) printf 'other' ;;
  esac
}

diagnose_install_failure() {
  local selector="$1" data name desired ready updated available unavailable
  local pod phase scheduled schedule_reason containers container name2 waiting terminated restarts
  printf '[runtime-kind-smoke] best-effort readiness diagnostics (safe fields only)\n' >&2
  if data="$(kubectl_in_dind get deployment --namespace "${NAMESPACE}" --selector "${selector}" \
      -o 'jsonpath={range .items[*]}{.metadata.name}{"|"}{.spec.replicas}{"|"}{.status.readyReplicas}{"|"}{.status.updatedReplicas}{"|"}{.status.availableReplicas}{"|"}{.status.unavailableReplicas}{"\n"}{end}' 2>/dev/null)"; then
    while IFS='|' read -r name desired ready updated available unavailable; do
      [[ -n "${name}" && "${name}" =~ ^[a-z0-9][a-z0-9.-]{0,62}$ ]] || continue
      [[ "${desired}" =~ ^[0-9]+$ ]] || desired=unknown
      [[ "${ready}" =~ ^[0-9]+$ ]] || ready=unknown
      [[ "${updated}" =~ ^[0-9]+$ ]] || updated=unknown
      [[ "${available}" =~ ^[0-9]+$ ]] || available=unknown
      [[ "${unavailable}" =~ ^[0-9]+$ ]] || unavailable=unknown
      printf '[runtime-kind-smoke] deployment name=%s desired=%s ready=%s updated=%s available=%s unavailable=%s\n' \
        "$name" "${desired:-unknown}" "${ready:-unknown}" "${updated:-unknown}" "${available:-unknown}" "${unavailable:-unknown}" >&2
    done <<<"${data}"
  fi
  if data="$(kubectl_in_dind get pods --namespace "${NAMESPACE}" --selector "${selector}" \
      -o 'jsonpath={range .items[*]}{.metadata.name}{"|"}{.status.phase}{"|"}{.status.conditions[?(@.type=="PodScheduled")].reason}{"|"}{range .status.containerStatuses[*]}{.name}{";"}{.restartCount}{";"}{.state.waiting.reason}{";"}{.state.terminated.reason}{","}{end}{"\n"}{end}' 2>/dev/null)"; then
    while IFS='|' read -r name phase schedule_reason containers; do
      [[ -n "${name}" && "${name}" =~ ^[a-z0-9][a-z0-9.-]{0,62}$ ]] || continue
      case "$phase" in Pending|Running|Succeeded|Failed|Unknown) ;; *) phase=unknown ;; esac
      printf '[runtime-kind-smoke] pod name=%s phase=%s scheduling_reason=%s\n' "$name" "$phase" "$(safe_reason "$schedule_reason")" >&2
      local item
      IFS=',' read -ra items <<<"${containers}"
      for item in "${items[@]}"; do
        IFS=';' read -r container restarts waiting terminated <<<"${item}"
        [[ "${container}" =~ ^[a-z0-9][a-z0-9.-]{0,62}$ ]] || continue
        [[ "${restarts}" =~ ^[0-9]+$ ]] || restarts=unknown
        printf '[runtime-kind-smoke] container name=%s restarts=%s waiting=%s terminated=%s\n' \
          "$container" "$restarts" "$(safe_reason "$waiting")" "$(safe_reason "$terminated")" >&2
      done
    done <<<"${data}"
  fi
}

install_with_diagnostics() {
  local selector="$1"
  shift
  local status=0
  if helm_in_dind "$@" >/dev/null 2>&1; then return 0; else status=$?; fi
  diagnose_install_failure "${selector}"
  return "$status"
}

if [[ "${RUNTIME_KIND_SMOKE_DIAGNOSTICS_SELF_TEST:-}" == true ]]; then
  NAMESPACE='runtime-kind-smoke-test'
  DIND_CONTAINER_ID='mock'
  RELEASE_NAME='runtime-kind-smoke-test'
  APP_KEY='deployment'
  helm_in_dind() { printf 'install-secret-sentinel\n' >&2; return 37; }
  kubectl_in_dind() {
    [[ "$*" == *'--namespace runtime-kind-smoke-test'* ]] || return 90
    case "$*" in
      *'get deployment '*) printf 'runtime-kind-smoke-test-deployment|1|0|0|0|1\n' ;;
      *'get pods '*) printf 'runtime-kind-smoke-test-deployment-abc|Pending|Unschedulable|nginx;2;ImagePullBackOff;\n' ;;
      *) return 91 ;;
    esac
  }
  tmp="$(mktemp)"
  trap 'rm -f -- "${tmp}"' EXIT
  # Capture the diagnostic stream to assert allowlisting and redaction.
  status=0
  { install_with_diagnostics 'app.kubernetes.io/instance=runtime-kind-smoke-test,app.kubernetes.io/name=deployment' install mock; } 2>"${tmp}" || status=$?
  [[ "$status" == 37 ]] || exit 92
  grep -q 'best-effort readiness diagnostics' "${tmp}" || exit 93
  grep -q 'deployment name=.*ready=0' "${tmp}" || exit 94
  grep -q 'pod name=.*phase=Pending scheduling_reason=Unschedulable' "${tmp}" || exit 95
  grep -q 'container name=nginx restarts=2 waiting=ImagePullBackOff' "${tmp}" || exit 96
  if grep -Eq 'secret-sentinel|install-secret|message|manifest|raw-json' "${tmp}"; then exit 97; fi
  printf '[runtime-kind-smoke-diagnostics-regression] ordering, allowlisting, redaction, exit preservation PASS\n'
  exit 0
fi

cleanup() {
  local status="$?"
  local cleanup_failed=0
  trap - EXIT
  set +e

  if [[ "${DIND_VALIDATED}" == true && "${NAMESPACE_CREATED}" == true ]]; then
    if ! kubectl_in_dind delete namespace "${NAMESPACE}" \
      --ignore-not-found=true --wait=true --timeout=120s >/dev/null 2>&1; then
      printf '[runtime-kind-smoke] WARNING: failed to remove the smoke namespace\n' >&2
      cleanup_failed=1
    fi
  fi

  if [[ "${DIND_VALIDATED}" == true && "${REMOTE_DIR_CREATED}" == true ]]; then
    if ! docker exec "${DIND_CONTAINER_ID}" rm -rf -- "${REMOTE_DIR}" >/dev/null 2>&1; then
      printf '[runtime-kind-smoke] WARNING: failed to remove temporary DinD files\n' >&2
      cleanup_failed=1
    fi
  fi

  if [[ -n "${LOCAL_TMP}" && -d "${LOCAL_TMP}" ]]; then
    if ! rm -rf -- "${LOCAL_TMP}"; then
      printf '[runtime-kind-smoke] WARNING: failed to remove local temporary files\n' >&2
      cleanup_failed=1
    fi
  fi

  if (( status == 0 && cleanup_failed != 0 )); then
    status=1
  fi
  if (( status != 0 )); then
    printf '[runtime-kind-smoke] exiting with status %s after cleanup\n' "${status}" >&2
  fi
  exit "${status}"
}
trap cleanup EXIT

if [[ ! "${DIND_CONTAINER_ID}" =~ ^[0-9a-f]{64}$ ]]; then
  die 'DIND_CONTAINER_ID must be a full lowercase 64-character Docker container ID'
fi
inspected_id="$(docker inspect --type container --format '{{.Id}}' "${DIND_CONTAINER_ID}")"
if [[ "${inspected_id}" != "${DIND_CONTAINER_ID}" ]]; then
  die 'DIND_CONTAINER_ID did not match the inspected container identity'
fi
DIND_VALIDATED=true

if [[ ! -f "${EXAMPLE_VALUES}" ]]; then
  die 'deployment example values file is missing'
fi
HELM_BIN="$(command -v helm)"
if [[ ! -x "${HELM_BIN}" ]]; then
  die 'Helm executable is unavailable on the job runner'
fi

LOCAL_TMP="$(mktemp -d)"
suffix="$(printf '%x-%04x' "$$" "${RANDOM}")"
RELEASE_NAME="runtime-kind-smoke-${suffix}"
NAMESPACE="${RELEASE_NAME}"
REMOTE_DIR="/tmp/${RELEASE_NAME}"

# Keep the replica overlays and resource selection tied to the fixture instead
# of embedding generated resource names or the app key in this smoke test.
fixture_metadata="$(python3 - "${EXAMPLE_VALUES}" \
  "${LOCAL_TMP}/replicas-one.yaml" "${LOCAL_TMP}/replicas-two.yaml" <<'PY'
import re
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as source:
    values = yaml.safe_load(source) or {}
apps = values.get("apps")
if not isinstance(apps, dict) or len(apps) != 1:
    raise SystemExit("deployment smoke fixture must define exactly one app")
app_name, app = next(iter(apps.items()))
if not isinstance(app_name, str) or not re.fullmatch(r"[a-z0-9](?:[-a-z0-9]*[a-z0-9])?", app_name):
    raise SystemExit("deployment smoke fixture app key must be a DNS label")
if not isinstance(app, dict) or app.get("image") != "docker.io/nginx/nginx-unprivileged:1.31.11@sha256:87cd6e890c9addbe788e5d6ca2eeef0d7eef4ae287a26ed8e7c0dce5e8e32087":
    raise SystemExit("deployment smoke fixture must use its pinned official unprivileged nginx image")
if app.get("type", "Deployment") != "Deployment":
    raise SystemExit("deployment smoke fixture must render a Deployment")

for replicas, path in ((1, sys.argv[2]), (2, sys.argv[3])):
    with open(path, "w", encoding="utf-8") as overlay:
        yaml.safe_dump({"apps": {app_name: {"replicas": replicas}}}, overlay, sort_keys=False)

print(app_name)
PY
)"
mapfile -t fixture_fields <<<"${fixture_metadata}"
if (( ${#fixture_fields[@]} != 1 )); then
  die 'could not read app key from the deployment fixture'
fi
APP_KEY="${fixture_fields[0]}"

printf '[runtime-kind-smoke] package current chart locally\n'
helm package "${CHART_DIR}" --destination "${LOCAL_TMP}"
packages=("${LOCAL_TMP}"/*.tgz)
if (( ${#packages[@]} != 1 )) || [[ ! -f "${packages[0]}" ]]; then
  die 'expected exactly one local chart package'
fi
CHART_PACKAGE="${packages[0]}"

# Derive the runtime oracle from this exact package and values combination.
# Keep rendered manifests and Helm diagnostics local; never print them to CI logs.
if ! helm template "${RELEASE_NAME}" "${CHART_PACKAGE}" \
  --namespace "${NAMESPACE}" \
  --values "${EXAMPLE_VALUES}" \
  --values "${LOCAL_TMP}/replicas-one.yaml" \
  >"${LOCAL_TMP}/rendered.yaml" 2>"${LOCAL_TMP}/helm-template.stderr"; then
  die 'local Helm render for the runtime image oracle failed'
fi
if ! EXPECTED_IMAGE="$(python3 - "${LOCAL_TMP}/rendered.yaml" "${APP_KEY}" <<'PY'
import re
import sys

import yaml

with open(sys.argv[1], encoding="utf-8") as source:
    documents = [document for document in yaml.safe_load_all(source) if isinstance(document, dict)]
app_key = sys.argv[2]
matches = [
    document for document in documents
    if document.get("kind") == "Deployment"
    and document.get("metadata", {}).get("labels", {}).get("app.kubernetes.io/name") == app_key
]
if len(matches) != 1:
    raise SystemExit(1)
containers = matches[0].get("spec", {}).get("template", {}).get("spec", {}).get("containers")
if not isinstance(containers, list) or len(containers) != 1:
    raise SystemExit(1)
image = containers[0].get("image")
if not isinstance(image, str) or not re.fullmatch(r"[^\s@]+@sha256:[0-9a-f]{64}", image):
    raise SystemExit(1)
print(image)
PY
)"; then
  die 'could not derive one pinned image from the local rendered Deployment'
fi
if [[ ! "${EXPECTED_IMAGE}" =~ ^[^[:space:]@]+@sha256:[0-9a-f]{64}$ ]]; then
  die 'local rendered Deployment image is not pinned by a SHA-256 digest'
fi

printf '[runtime-kind-smoke] stage package, fixture, overlays, and Helm in DinD\n'
create_remote_dir
stage_files \
  "${HELM_BIN}" helm \
  "${CHART_PACKAGE}" chart.tgz \
  "${EXAMPLE_VALUES}" values.yaml \
  "${LOCAL_TMP}/replicas-one.yaml" replicas-one.yaml \
  "${LOCAL_TMP}/replicas-two.yaml" replicas-two.yaml
docker exec "${DIND_CONTAINER_ID}" chmod 0755 "${REMOTE_DIR}/helm"

local_chart_sha="$(sha256sum "${CHART_PACKAGE}" | cut -d ' ' -f 1)"
remote_chart_sha="$(docker exec "${DIND_CONTAINER_ID}" sha256sum "${REMOTE_DIR}/chart.tgz" | cut -d ' ' -f 1)"
local_helm_sha="$(sha256sum "${HELM_BIN}" | cut -d ' ' -f 1)"
remote_helm_sha="$(docker exec "${DIND_CONTAINER_ID}" sha256sum "${REMOTE_DIR}/helm" | cut -d ' ' -f 1)"
if [[ "${local_chart_sha}" != "${remote_chart_sha}" || "${local_helm_sha}" != "${remote_helm_sha}" ]]; then
  die 'temporary DinD copy integrity check failed'
fi

context="$(kubectl_in_dind config current-context)"
if [[ "${context}" != 'kind-uchart-api-dry-run' ]]; then
  die 'the current kubeconfig context is not the isolated api-dry-run kind cluster'
fi
helm_in_dind version --short

printf '[runtime-kind-smoke] create temporary namespace and install revision 1 at one replica\n'
if kubectl_in_dind get namespace "${NAMESPACE}" >/dev/null 2>&1; then
  die 'the generated smoke namespace already exists'
fi
kubectl_in_dind create namespace "${NAMESPACE}"
NAMESPACE_CREATED=true
if install_with_diagnostics "app.kubernetes.io/instance=${RELEASE_NAME},app.kubernetes.io/name=${APP_KEY}" \
  install "${RELEASE_NAME}" "${REMOTE_DIR}/chart.tgz" \
  --namespace "${NAMESPACE}" \
  --values "${REMOTE_DIR}/values.yaml" \
  --values "${REMOTE_DIR}/replicas-one.yaml" \
  --wait --timeout 5m; then
  :
else
  install_status=$?
  exit "${install_status}"
fi

deployments="$(kubectl_in_dind get deployments --namespace "${NAMESPACE}" \
  --selector "app.kubernetes.io/instance=${RELEASE_NAME},app.kubernetes.io/name=${APP_KEY}" \
  -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')"
services="$(kubectl_in_dind get services --namespace "${NAMESPACE}" \
  --selector "app.kubernetes.io/instance=${RELEASE_NAME},app.kubernetes.io/component=${APP_KEY}" \
  -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}')"
if [[ -z "${deployments}" || "${deployments}" == *$'\n'* ]]; then
  die 'expected exactly one fixture Deployment in the smoke release'
fi
if [[ -z "${services}" || "${services}" == *$'\n'* ]]; then
  die 'expected exactly one fixture Service in the smoke release'
fi
DEPLOYMENT_NAME="${deployments}"
SERVICE_NAME="${services}"

actual_image="$(kubectl_in_dind get deployment "${DEPLOYMENT_NAME}" --namespace "${NAMESPACE}" \
  -o 'jsonpath={.spec.template.spec.containers[0].image}')"
if [[ "${actual_image}" != "${EXPECTED_IMAGE}" ]]; then
  die 'installed Deployment image does not match the deployment fixture'
fi
service_port="$(kubectl_in_dind get service "${SERVICE_NAME}" --namespace "${NAMESPACE}" \
  -o 'jsonpath={range .spec.ports[*]}{.port}{"\n"}{end}')"
if [[ ! "${service_port}" =~ ^[0-9]{1,5}$ ]] || (( service_port < 1 || service_port > 65535 )); then
  die 'fixture Service must expose exactly one valid HTTP port'
fi
HTTP_URL="http://${SERVICE_NAME}.${NAMESPACE}.svc.cluster.local:${service_port}/"

verify_endpoints() {
  local expected="$1"
  local addresses=""
  local endpoint_count=0
  local attempt

  for (( attempt = 1; attempt <= 60; attempt++ )); do
    if addresses="$(kubectl_in_dind get endpoints "${SERVICE_NAME}" --namespace "${NAMESPACE}" \
      -o 'jsonpath={range .subsets[*].addresses[*]}{.ip}{"\n"}{end}' 2>/dev/null)"; then
      endpoint_count=0
      if [[ -n "${addresses}" ]]; then
        endpoint_count="$(printf '%s\n' "${addresses}" | wc -l | tr -d '[:space:]')"
      fi
      if [[ "${endpoint_count}" =~ ^[0-9]+$ ]] && (( endpoint_count == expected )); then
        printf '[runtime-kind-smoke] Service endpoints ready: %s\n' "${endpoint_count}"
        return 0
      fi
    fi
    sleep 2
  done

  die "Service endpoints did not converge to ${expected} ready address(es)"
}

verify_http() {
  local phase="$1"
  local probe_pod="${RELEASE_NAME}-${phase}-http"
  local pod_phase=""
  local attempt

  kubectl_in_dind run "${probe_pod}" --namespace "${NAMESPACE}" \
    --image='docker.io/library/busybox:1.36@sha256:73aaf090f3d85aa34ee199857f03fa3a95c8ede2ffd4cc2cdb5b94e566b11662' --restart=Never --command -- \
    sh -ec 'for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do if wget -q -O /dev/null "$1"; then exit 0; fi; sleep 2; done; exit 1' \
    sh "${HTTP_URL}"

  for (( attempt = 1; attempt <= 90; attempt++ )); do
    if pod_phase="$(kubectl_in_dind get pod "${probe_pod}" --namespace "${NAMESPACE}" \
      -o 'jsonpath={.status.phase}' 2>/dev/null)"; then
      case "${pod_phase}" in
        Succeeded)
          kubectl_in_dind delete pod "${probe_pod}" --namespace "${NAMESPACE}" \
            --wait=true --timeout=60s >/dev/null
          printf '[runtime-kind-smoke] HTTP GET succeeded through temporary BusyBox Pod (%s)\n' "${phase}"
          return 0
          ;;
        Failed)
          die "temporary BusyBox HTTP probe failed during ${phase}"
          ;;
      esac
    fi
    sleep 2
  done

  die "temporary BusyBox HTTP probe timed out during ${phase}"
}

verify_state() {
  local expected_replicas="$1"
  local phase="$2"
  local state

  kubectl_in_dind wait --namespace "${NAMESPACE}" \
    --for=condition=Available "deployment/${DEPLOYMENT_NAME}" --timeout=180s
  state="$(kubectl_in_dind get deployment "${DEPLOYMENT_NAME}" --namespace "${NAMESPACE}" \
    -o 'jsonpath={.spec.replicas}{" "}{.status.readyReplicas}')"
  if [[ "${state}" != "${expected_replicas} ${expected_replicas}" ]]; then
    die "Deployment did not reach ${expected_replicas} desired and ready replica(s) during ${phase}"
  fi
  verify_endpoints "${expected_replicas}"
  verify_http "${phase}"
}

verify_state 1 install

printf '[runtime-kind-smoke] upgrade revision 2 to two replicas\n'
helm_in_dind upgrade "${RELEASE_NAME}" "${REMOTE_DIR}/chart.tgz" \
  --namespace "${NAMESPACE}" \
  --values "${REMOTE_DIR}/values.yaml" \
  --values "${REMOTE_DIR}/replicas-two.yaml" \
  --wait --timeout 5m
verify_state 2 upgrade

printf '[runtime-kind-smoke] rollback to revision 1\n'
helm_in_dind rollback "${RELEASE_NAME}" 1 --namespace "${NAMESPACE}" --wait --timeout 5m
verify_state 1 rollback

printf '[runtime-kind-smoke] uninstall release and remove namespace\n'
helm_in_dind uninstall "${RELEASE_NAME}" --namespace "${NAMESPACE}" --wait --timeout 5m
kubectl_in_dind delete namespace "${NAMESPACE}" --wait=true --timeout=120s
NAMESPACE_CREATED=false
if kubectl_in_dind get namespace "${NAMESPACE}" >/dev/null 2>&1; then
  die 'smoke namespace still exists after cleanup'
fi

printf '[runtime-kind-smoke] ALL PASSED\n'
