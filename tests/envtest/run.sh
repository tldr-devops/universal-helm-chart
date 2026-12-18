#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
HARNESS_DIR="${ROOT}/tests/envtest"
GO_IMAGE="docker.io/library/golang:1.26.12-bookworm@sha256:e3f6547f673c938b5f12db74f18a76c619f4c424cdd2939a56fd8b49d18e169c"
PYTHON_IMAGE="docker.io/library/python:3.11.18-slim-bookworm@sha256:0f6686ddd2ccdb042d2b5b15f1cc6f015b2fdf5dc159fcccd9d4ad9d70904898"
runner_args=()
preflight_only=false
mature_releases=false

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --preflight-only)
      if [[ "${preflight_only}" == true ]]; then
        printf '[envtest] blocked reason=InvalidArguments field=run.sh\n' >&2
        exit 2
      fi
      preflight_only=true
      runner_args+=(--preflight-only)
      ;;
    --mature-releases)
      if [[ "${mature_releases}" == true ]]; then
        printf '[envtest] blocked reason=InvalidArguments field=matureReleases\n' >&2
        exit 2
      fi
      mature_releases=true
      runner_args+=(--mature-releases)
      ;;
    *)
      printf '[envtest] blocked reason=InvalidArguments field=run.sh\n' >&2
      exit 2
      ;;
  esac
  shift
done

if [[ "$(id -u)" -eq 0 ]]; then
  printf '[envtest] blocked reason=RootlessRequired field=runtime\n' >&2
  exit 2
fi
if [[ "$(uname -m)" != "x86_64" ]]; then
  printf '[envtest] blocked reason=UnsupportedArchitecture field=linux-amd64\n' >&2
  exit 2
fi
if ! command -v podman >/dev/null 2>&1; then
  printf '[envtest] blocked reason=PodmanUnavailable field=runtime\n' >&2
  exit 2
fi
if ! command -v mktemp >/dev/null 2>&1; then
  printf '[envtest] blocked reason=TempUnavailable field=runtime\n' >&2
  exit 2
fi
if [[ "$(podman info --format '{{.Host.Security.Rootless}}')" != "true" ]]; then
  printf '[envtest] blocked reason=RootlessRequired field=runtime\n' >&2
  exit 2
fi

for path in Chart.yaml values.yaml values.schema.json templates examples tests/api_dry_run.py tests/_discover_fixtures.py \
  tests/envtest/go.mod tests/envtest/go.sum tests/envtest/main.go tests/envtest/main_test.go \
  tests/envtest/assets.lock.json tests/envtest/requirements.lock tests/envtest/download_assets.py; do
  if [[ ! -e "${ROOT}/${path}" ]]; then
    printf '[envtest] blocked reason=MissingInput field=%s\n' "${path//[^A-Za-z0-9_.\/-]/_}" >&2
    exit 2
  fi
done

uid="$(id -u)"
gid="$(id -g)"
temp_parent="${TMPDIR:-/tmp}"
if [[ ! -d "${temp_parent}" || ! -w "${temp_parent}" ]]; then
  printf '[envtest] blocked reason=TempUnavailable field=runtime\n' >&2
  exit 2
fi
scratch="$(mktemp -d "${temp_parent%/}/universal-helm-chart-envtest.XXXXXXXX")"
cleanup() {
	if [[ -n "${scratch}" && -d "${scratch}" ]]; then
		# Go's module cache may leave read-only directories; make only this
		# task-owned scratch removable before deleting it.
		chmod -R u+rwX -- "${scratch}" 2>/dev/null || true
		rm -rf -- "${scratch}"
	fi
}
trap cleanup EXIT
mkdir -p "${scratch}/envtest"

printf '[envtest] stage=compile-and-unit-tests mode=rootless,bridge\n'
# Bound executable Go build/test space separately from noexec /tmp and host scratch.
# The Kubernetes dependency graph needs more than the default 512 MiB temporary cap.
podman run --rm --pull=missing \
  --http-proxy=false \
  --network=bridge \
  --userns=keep-id \
  --user "${uid}:${gid}" \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  --read-only \
  --tmpfs /tmp:rw,size=512m,mode=1777,nosuid,nodev,noexec \
  --tmpfs /go-tmp:rw,size=2g,mode=1777,nosuid,nodev,exec \
  --mount "type=bind,src=${HARNESS_DIR},dst=/src,ro" \
  --volume "${scratch}:/out:rw,noexec,nosuid,nodev" \
  --workdir /src \
  --env HOME=/tmp \
  --env GOPATH=/out/go \
  --env GOMODCACHE=/out/go/pkg/mod \
  --env GOCACHE=/out/go-cache \
  --env GOTMPDIR=/go-tmp \
  --env GOPROXY=https://proxy.golang.org \
  --env GOSUMDB=sum.golang.org \
  --env GOTOOLCHAIN=local \
  --env CGO_ENABLED=0 \
  --entrypoint /bin/sh "${GO_IMAGE}" -ec \
  'mkdir -p /out/go/pkg/mod /out/go-cache /out/runner && go mod download && go mod verify && go test -mod=readonly ./... && go build -mod=readonly -trimpath -o /out/runner/envtest-runner .'

printf '[envtest] stage=verified-assets-and-python-dependency mode=rootless,bridge\n'
podman run --rm --pull=missing \
  --http-proxy=false \
  --network=bridge \
  --userns=keep-id \
  --user "${uid}:${gid}" \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  --read-only \
  --tmpfs /tmp:rw,size=512m,mode=1777,nosuid,nodev,noexec \
  --mount "type=bind,src=${HARNESS_DIR},dst=/src,ro" \
  --volume "${scratch}:/out:rw,noexec,nosuid,nodev" \
  --workdir /src \
  --env HOME=/tmp \
  --env TMPDIR=/tmp \
  --env PIP_CACHE_DIR=/tmp/pip-cache \
  --env PIP_CONFIG_FILE=/dev/null \
  --env PIP_DISABLE_PIP_VERSION_CHECK=1 \
  --env PYTHONDONTWRITEBYTECODE=1 \
  --entrypoint /bin/sh "${PYTHON_IMAGE}" -ec \
  'python download_assets.py /out && python -m pip install --no-cache-dir --disable-pip-version-check --require-hashes --only-binary=:all: --index-url https://pypi.org/simple --target=/out/python-deps -r /src/requirements.lock'

mounts=(
  --mount "type=bind,src=${ROOT}/Chart.yaml,dst=/workspace/Chart.yaml,ro"
  --mount "type=bind,src=${ROOT}/values.yaml,dst=/workspace/values.yaml,ro"
  --mount "type=bind,src=${ROOT}/values.schema.json,dst=/workspace/values.schema.json,ro"
  --mount "type=bind,src=${ROOT}/templates,dst=/workspace/templates,ro"
  --mount "type=bind,src=${ROOT}/examples,dst=/workspace/examples,ro"
  --mount "type=bind,src=${ROOT}/tests/api_dry_run.py,dst=/workspace/tests/api_dry_run.py,ro"
  --mount "type=bind,src=${ROOT}/tests/_discover_fixtures.py,dst=/workspace/tests/_discover_fixtures.py,ro"
)
if [[ -f "${ROOT}/.helmignore" ]]; then
  mounts+=(--mount "type=bind,src=${ROOT}/.helmignore,dst=/workspace/.helmignore,ro")
fi
asset_mounts=(
  --volume "${scratch}/envtest:/tmp/envtest-input:ro,noexec,nosuid,nodev"
  --volume "${scratch}/helm:/tmp/helm-input:ro,noexec,nosuid,nodev"
  --volume "${scratch}/python-deps:/tmp/python-deps-input:ro,noexec,nosuid,nodev"
  --volume "${scratch}/runner:/tmp/runner-input:ro,noexec,nosuid,nodev"
)

printf '[envtest] stage=real-api-server-side-apply-dry-run mode=rootless,bridge\n'
# Execute only the built runner and verified tools after copying them off noexec scratch.
podman run --rm --pull=never \
  --http-proxy=false \
  --network=bridge \
  --userns=keep-id \
  --user "${uid}:${gid}" \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  --read-only \
  --tmpfs /tmp:rw,size=2g,mode=1777,nosuid,nodev,noexec \
  --tmpfs /workspace:rw,size=32m,mode=1777,nosuid,nodev,noexec \
  --tmpfs /opt:rw,size=512m,mode=1777,nosuid,nodev,exec \
  --workdir /workspace \
  --env PATH=/opt/helm:/usr/local/bin:/usr/bin:/bin \
  --env HOME=/tmp \
  --env TMPDIR=/tmp \
  --env PYTHONDONTWRITEBYTECODE=1 \
  --env PYTHONUNBUFFERED=1 \
  --env PYTHONPATH=/opt/python-deps \
  "${asset_mounts[@]}" \
  "${mounts[@]}" \
  --entrypoint /bin/sh "${PYTHON_IMAGE}" -ec \
  '
    mkdir -p /opt/envtest /opt/helm /opt/python-deps
    cp -R /tmp/envtest-input/. /opt/envtest/
    cp -R /tmp/helm-input/. /opt/helm/
    cp -R /tmp/python-deps-input/. /opt/python-deps/
    cp /tmp/runner-input/envtest-runner /opt/envtest-runner
    chmod 0555 /opt/envtest/etcd /opt/envtest/kube-apiserver /opt/envtest/kubectl /opt/helm/helm /opt/envtest-runner
    python3 /workspace/tests/api_dry_run.py --self-test-mature-releases
    exec /opt/envtest-runner --chart-root /workspace "$@"
  ' \
  envtest-runner "${runner_args[@]}"
