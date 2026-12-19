#!/usr/bin/env python3
"""Validate every positive chart example against an isolated kind API server.

Upstream CRDs are downloaded as data from their official GitHub releases or
release tags. No integration controller or webhook is installed. Resources
whose CRD version would require a conversion webhook are rejected explicitly.
"""

from __future__ import annotations

import argparse
import contextlib
import copy
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
from collections import Counter
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, quote, unquote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener, urlopen

import yaml

from _discover_fixtures import discover_fixtures


ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "examples"
KUBECONFIG = "/tmp/universal-helm-chart-api-dry-run/kubeconfig"
MIN_RELEASE_AGE = timedelta(hours=24)
MAX_DOWNLOAD_BYTES = 32 * 1024 * 1024
API_USER_AGENT = "universal-helm-chart-api-dry-run"
API_TOKEN_ENV = "API_DRY_RUN_GITHUB_TOKEN"
CILIUM_CRD_ROOT = "pkg/k8s/apis/cilium.io/client/crds"
ARGO_CRD_ROOT = "manifests/crds"
ARGO_CRD_FILES = frozenset(
    {
        "manifests/crds/application-crd.yaml",
        "manifests/crds/applicationset-crd.yaml",
        "manifests/crds/appproject-crd.yaml",
    }
)

# Canonical source identities and permitted release assets/content paths.
# A GitHub hostname alone is never sufficient to authorize a CRD source.
OFFICIAL_REPOSITORIES = frozenset(
    {
        "kubernetes-sigs/gateway-api",
        "cert-manager/cert-manager",
        "external-secrets/external-secrets",
        "bitnami/sealed-secrets",
        "kedacore/keda",
        "prometheus-operator/prometheus-operator",
        "cilium/cilium",
        "argoproj/argo-cd",
    }
)
CRD_SOURCE_REPOSITORIES = (
    "kubernetes-sigs/gateway-api",
    "cert-manager/cert-manager",
    "external-secrets/external-secrets",
    "bitnami/sealed-secrets",
    "kedacore/keda",
    "prometheus-operator/prometheus-operator",
    "cilium/cilium",
    "argoproj/argo-cd",
)
RELEASE_ASSETS = {
    "kubernetes-sigs/gateway-api": frozenset({"experimental-install.yaml"}),
    "cert-manager/cert-manager": frozenset({"cert-manager.crds.yaml"}),
    "bitnami/sealed-secrets": frozenset({"controller.yaml"}),
    "prometheus-operator/prometheus-operator": frozenset({"stripped-down-crds.yaml"}),
}
ESO_CRD_FILE = "deploy/crds/bundle.yaml"


def take_workflow_github_token() -> str | None:
    """Consume only the workflow-provided token; local runs stay anonymous."""
    token = os.environ.pop(API_TOKEN_ENV, None)
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return None
    return token


GITHUB_API_TOKEN = take_workflow_github_token()


def subprocess_environment() -> dict[str, str]:
    """Keep credentials and ambient cluster selection out of child processes."""
    environment = os.environ.copy()
    environment.pop(API_TOKEN_ENV, None)
    environment.pop("KUBECONFIG", None)
    environment.pop("USE_EXISTING_CLUSTER", None)
    return environment


class NoCredentialRedirectHandler(HTTPRedirectHandler):
    """Fail closed rather than forwarding an API credential through a redirect."""

    def redirect_request(
        self,
        req: Any,
        fp: Any,
        code: int,
        msg: str,
        headers: Any,
        newurl: str,
    ) -> Request | None:
        if req.has_header("Authorization"):
            return None
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def open_https_request(request: Request, timeout: int) -> Any:
    if request.has_header("Authorization"):
        return build_opener(NoCredentialRedirectHandler()).open(request, timeout=timeout)
    return urlopen(request, timeout=timeout)


class KubernetesYamlLoader(yaml.SafeLoader):
    """Safe YAML 1.2 scalar handling for Kubernetes CRD manifests."""


KubernetesYamlLoader.yaml_implicit_resolvers = copy.deepcopy(yaml.SafeLoader.yaml_implicit_resolvers)
for _first, _resolvers in list(KubernetesYamlLoader.yaml_implicit_resolvers.items()):
    KubernetesYamlLoader.yaml_implicit_resolvers[_first] = [
        (tag, pattern) for tag, pattern in _resolvers if tag != "tag:yaml.org,2002:bool"
    ]
KubernetesYamlLoader.add_implicit_resolver(
    "tag:yaml.org,2002:bool",
    re.compile(r"^(?:true|false)$", re.IGNORECASE),
    list("tTfF"),
)
KubernetesYamlLoader.add_constructor(
    "tag:yaml.org,2002:value",
    lambda loader, node: loader.construct_scalar(node),
)


class GateError(RuntimeError):
    """A validation or trusted-source error that must fail the gate."""


@dataclass(frozen=True)
class Fixture:
    name: str
    namespace: str
    manifest: bytes
    documents: list[dict[str, Any]]


def fail(message: str) -> None:
    raise GateError(message)


def validate_repository(repo: str) -> None:
    if repo not in OFFICIAL_REPOSITORIES:
        fail(f"repository is not in the exact official source allowlist: {repo}")


def validate_contents_path(repo: str, path: str) -> None:
    validate_repository(repo)
    if repo == "external-secrets/external-secrets" and path == ESO_CRD_FILE:
        return
    if repo == "cilium/cilium" and (path == CILIUM_CRD_ROOT or path.startswith(CILIUM_CRD_ROOT + "/")):
        return
    if repo == "argoproj/argo-cd" and (path == ARGO_CRD_ROOT or path in ARGO_CRD_FILES):
        return
    fail(f"source path is not in the exact allowlist for {repo}: {path}")


def validate_github_api_url(url: str) -> None:
    parsed = urlsplit(url)
    if (
        parsed.scheme != "https"
        or parsed.netloc != "api.github.com"
        or parsed.hostname != "api.github.com"
        or parsed.username
        or parsed.password
    ):
        fail("refusing GitHub API URL outside the official API origin")
    if (
        not parsed.path.startswith("/")
        or parsed.path.endswith("/")
        or "//" in parsed.path
        or "%" in parsed.path
    ):
        fail("refusing non-canonical GitHub API path")
    parts = parsed.path[1:].split("/")
    if len(parts) < 4 or parts[0] != "repos":
        fail("refusing GitHub API endpoint outside the source allowlist")
    repo = f"{parts[1]}/{parts[2]}"
    validate_repository(repo)
    endpoint = parts[3:]
    if endpoint == ["releases", "latest"]:
        if parsed.query or parsed.fragment:
            fail(f"unexpected release query or fragment for {repo}")
        return
    if endpoint == ["releases"]:
        if parsed.query != "per_page=100" or parsed.fragment:
            fail(f"unexpected release-list query or fragment for {repo}")
        return
    if endpoint[0] == "contents":
        path = "/".join(endpoint[1:])
        validate_contents_path(repo, path)
        query = parse_qs(parsed.query, strict_parsing=True)
        if set(query) != {"ref"} or len(query["ref"]) != 1 or parsed.fragment:
            fail(f"unexpected GitHub contents query for {repo}:{path}")
        return
    fail(f"GitHub API endpoint is not allowlisted for {repo}")


def read_https(
    url: str,
    *,
    allowed_hosts: set[str],
    accept: str | None = None,
    expected_final_path: str | None = None,
    github_api_token: str | None = None,
) -> bytes:
    parsed = urlsplit(url)
    if parsed.scheme != "https" or parsed.hostname not in allowed_hosts:
        fail(f"refusing untrusted URL: {parsed.scheme}://{parsed.hostname or '<missing-host>'}")

    headers = {"User-Agent": API_USER_AGENT}
    if accept:
        headers["Accept"] = accept
    if github_api_token:
        if allowed_hosts != {"api.github.com"}:
            fail("refusing to use GitHub API credentials outside the official API origin")
        validate_github_api_url(url)
        if "\r" in github_api_token or "\n" in github_api_token:
            fail("refusing malformed GitHub API credential")
        headers["Authorization"] = f"Bearer {github_api_token}"
    request = Request(url, headers=headers)
    try:
        with open_https_request(request, timeout=60) as response:
            final_url = urlsplit(response.geturl())
            if final_url.hostname not in allowed_hosts:
                fail(f"unexpected HTTPS redirect host: {final_url.hostname or '<missing-host>'}")
            if expected_final_path is not None and unquote(final_url.path) != expected_final_path:
                fail("unexpected redirected GitHub source path")
            payload = response.read(MAX_DOWNLOAD_BYTES + 1)
    except HTTPError as exc:
        rate_limit = exc.headers.get("X-RateLimit-Remaining") if exc.headers else None
        detail = f" (GitHub API remaining quota: {rate_limit})" if rate_limit is not None else ""
        fail(f"upstream request failed with HTTP {exc.code}{detail}: {url}")
    except URLError as exc:
        fail(f"upstream request failed: {url} ({exc.reason})")

    if len(payload) > MAX_DOWNLOAD_BYTES:
        fail(f"upstream file exceeded {MAX_DOWNLOAD_BYTES} bytes: {url}")
    return payload


def github_json(url: str, *, token: str | None = None) -> Any:
    validate_github_api_url(url)
    body = read_https(
        url,
        allowed_hosts={"api.github.com"},
        accept="application/vnd.github+json",
        github_api_token=GITHUB_API_TOKEN if token is None else token,
    )
    try:
        return json.loads(body)
    except json.JSONDecodeError as exc:
        fail(f"GitHub API returned invalid JSON for {url}: {exc}")


def validate_stable_release_metadata(repo: str, release: Any) -> dict[str, Any]:
    if (
        not isinstance(release, dict)
        or release.get("draft") is not False
        or release.get("prerelease") is not False
    ):
        fail(f"no stable release metadata for {repo}")
    tag = release.get("tag_name")
    published_at = release.get("published_at")
    html_url = release.get("html_url", "")
    if not isinstance(tag, str) or not tag or not isinstance(published_at, str):
        fail(f"incomplete stable release metadata for {repo}")
    release_page = urlsplit(html_url)
    if (
        release_page.scheme != "https"
        or release_page.hostname != "github.com"
        or release_page.path != f"/{repo}/releases/tag/{tag}"
        or release_page.query
        or release_page.fragment
    ):
        fail(f"unexpected release page for {repo}: {html_url}")
    release_publication_time(repo, release)
    return release


def release_timestamp(repo: str, release: dict[str, Any], field: str) -> datetime:
    value = release.get(field)
    if not isinstance(value, str):
        fail(f"incomplete {field} metadata for {repo}@{release.get('tag_name', '<unknown>')}")
    try:
        timestamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        fail(f"invalid {field} for {repo}@{release.get('tag_name', '<unknown>')}: {exc}")
    if timestamp.tzinfo is None or timestamp.utcoffset() is None:
        fail(f"release {field} lacks a timezone for {repo}@{release.get('tag_name', '<unknown>')}")
    return timestamp.astimezone(timezone.utc)


def release_publication_time(repo: str, release: dict[str, Any]) -> datetime:
    return release_timestamp(repo, release, "published_at")


def release_created_time(repo: str, release: dict[str, Any]) -> datetime:
    return release_timestamp(repo, release, "created_at")


def require_mature_release(repo: str, release: dict[str, Any], *, now: datetime | None = None) -> None:
    checked_at = now or datetime.now(timezone.utc)
    if checked_at - release_publication_time(repo, release) < MIN_RELEASE_AGE:
        fail(f"latest stable release {repo}@{release['tag_name']} is less than 24 hours old; refusing it")


def latest_release_metadata(repo: str) -> dict[str, Any]:
    validate_repository(repo)
    release = github_json(f"https://api.github.com/repos/{repo}/releases/latest")
    return validate_stable_release_metadata(repo, release)


def latest_release(repo: str) -> dict[str, Any]:
    release = latest_release_metadata(repo)
    require_mature_release(repo, release)
    return release


def mature_release_from_bounded_page(
    repo: str,
    latest: dict[str, Any],
    *,
    cutoff: datetime,
) -> dict[str, Any]:
    url = f"https://api.github.com/repos/{repo}/releases?per_page=100"
    releases = github_json(url)
    if not isinstance(releases, list) or len(releases) > 100:
        fail(f"invalid bounded release list for {repo}")
    latest_rows = [release for release in releases if isinstance(release, dict) and release.get("tag_name") == latest["tag_name"]]
    if len(latest_rows) != 1:
        fail(f"bounded release list did not contain exactly one latest tag for {repo}@{latest['tag_name']}")
    latest_row = validate_stable_release_metadata(repo, latest_rows[0])
    if (
        latest_row.get("html_url") != latest.get("html_url")
        or latest_row.get("draft") != latest.get("draft")
        or latest_row.get("prerelease") != latest.get("prerelease")
        or release_publication_time(repo, latest_row) != release_publication_time(repo, latest)
        or release_created_time(repo, latest_row) != release_created_time(repo, latest)
    ):
        fail(f"latest release metadata disagreed with the bounded release list for {repo}@{latest['tag_name']}")
    latest_created = release_created_time(repo, latest)

    candidates: list[tuple[datetime, datetime, str, dict[str, Any]]] = []
    for candidate in releases:
        if not isinstance(candidate, dict):
            fail(f"malformed release entry in bounded metadata for {repo}")
        if candidate.get("draft") is True or candidate.get("prerelease") is True:
            continue
        stable = validate_stable_release_metadata(repo, candidate)
        published = release_publication_time(repo, stable)
        if published <= cutoff:
            created = release_created_time(repo, stable)
            if created > latest_created:
                fail(f"bounded release metadata was newer than the latest endpoint for {repo}@{stable['tag_name']}")
            candidates.append((created, published, stable["tag_name"], stable))
    if not candidates:
        fail(f"no stable {repo} release at least 24 hours old within the first 100 releases")
    # Match GitHub's /releases/latest ordering; publication time is only the age cutoff.
    selected = max(candidates, key=lambda item: (item[0], item[1], item[2]))[3]
    require_mature_release(repo, selected, now=datetime.now(timezone.utc))
    return selected


def select_mature_release(
    repo: str,
    latest: dict[str, Any],
    *,
    now: datetime,
) -> tuple[dict[str, Any], str]:
    if now - release_publication_time(repo, latest) >= MIN_RELEASE_AGE:
        return latest, "latest"
    selected = mature_release_from_bounded_page(repo, latest, cutoff=now - MIN_RELEASE_AGE)
    return selected, "mature-fallback"


def resolve_mature_crd_releases() -> dict[str, dict[str, Any]]:
    """Resolve all eight official sources, with one bounded fallback page per recent latest."""
    now = datetime.now(timezone.utc)
    cutoff = now - MIN_RELEASE_AGE
    latest: dict[str, dict[str, Any]] = {}
    failures: list[str] = []
    for repo in CRD_SOURCE_REPOSITORIES:
        try:
            latest[repo] = latest_release_metadata(repo)
        except GateError as exc:
            print(f"[release-selection] blocked repo={repo} reason={exc}")
            failures.append(repo)

    selected: dict[str, dict[str, Any]] = {}
    for repo in CRD_SOURCE_REPOSITORIES:
        release = latest.get(repo)
        if release is None:
            continue
        try:
            selected[repo], selection = select_mature_release(repo, release, now=now)
            print(
                f"[release-selection] {repo}@{selected[repo]['tag_name']} "
                f"published={selected[repo]['published_at']} selection={selection}"
            )
        except GateError as exc:
            print(f"[release-selection] blocked repo={repo} reason={exc}")
            failures.append(repo)
    if failures:
        fail("could not resolve mature official CRD releases for: " + ", ".join(dict.fromkeys(failures)))
    return selected


def release_asset(repo: str, release: dict[str, Any], asset_name: str) -> tuple[bytes, str]:
    validate_repository(repo)
    if repo == "kedacore/keda":
        expected_asset = f"keda-{release['tag_name'].removeprefix('v')}-crds.yaml"
        if asset_name != expected_asset:
            fail(f"KEDA asset does not match the official release tag: {asset_name}")
    elif asset_name not in RELEASE_ASSETS.get(repo, frozenset()):
        fail(f"release asset is not in the exact source allowlist for {repo}: {asset_name}")
    matches = [asset for asset in release.get("assets", []) if asset.get("name") == asset_name]
    if len(matches) != 1:
        fail(f"expected exactly one {asset_name!r} release asset for {repo}@{release['tag_name']}")
    asset = matches[0]
    digest = asset.get("digest")
    if not isinstance(digest, str) or not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        fail(f"GitHub did not publish an expected SHA-256 digest for {repo}@{release['tag_name']} {asset_name}")

    url = asset.get("browser_download_url", "")
    parsed = urlsplit(url)
    expected_path = f"/{repo}/releases/download/{release['tag_name']}/{asset_name}"
    if (
        parsed.scheme != "https"
        or parsed.hostname != "github.com"
        or parsed.username
        or parsed.password
        or parsed.query
        or parsed.fragment
        or unquote(parsed.path) != expected_path
    ):
        fail(f"unexpected release asset URL for {repo}@{release['tag_name']} {asset_name}")

    payload = read_https(
        url,
        allowed_hosts={"github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"},
    )
    actual = hashlib.sha256(payload).hexdigest()
    expected = digest.removeprefix("sha256:")
    if actual != expected:
        fail(f"SHA-256 mismatch for {repo}@{release['tag_name']} {asset_name}")
    return payload, actual


def github_contents_url(repo: str, path: str, tag: str) -> str:
    validate_contents_path(repo, path)
    return (
        f"https://api.github.com/repos/{repo}/contents/{quote(path, safe='/')}"
        f"?ref={quote(tag, safe='')}"
    )


def raw_file(repo: str, tag: str, path: str, entry: dict[str, Any] | None = None) -> tuple[bytes, str]:
    validate_contents_path(repo, path)
    metadata = entry or github_json(github_contents_url(repo, path, tag))
    expected_path = f"/{repo}/{tag}/{path}"
    url = metadata.get("download_url", "")
    parsed = urlsplit(url)
    if (
        metadata.get("type") != "file"
        or metadata.get("path") != path
        or parsed.scheme != "https"
        or parsed.hostname != "raw.githubusercontent.com"
        or parsed.username
        or parsed.password
        or parsed.query
        or parsed.fragment
        or unquote(parsed.path) != expected_path
    ):
        fail(f"unexpected GitHub source metadata for {repo}@{tag}:{path}")

    blob_sha = metadata.get("sha", "")
    if not re.fullmatch(r"[0-9a-f]{40}", blob_sha):
        fail(f"missing Git blob identity for {repo}@{tag}:{path}")
    payload = read_https(
        url,
        allowed_hosts={"raw.githubusercontent.com"},
        expected_final_path=expected_path,
    )
    git_blob_sha = hashlib.sha1(b"blob " + str(len(payload)).encode() + b"\0" + payload).hexdigest()
    if git_blob_sha != blob_sha:
        fail(f"Git blob SHA-1 mismatch for {repo}@{tag}:{path}")
    return payload, hashlib.sha256(payload).hexdigest()


def flatten_documents(value: Any, source: str) -> list[dict[str, Any]]:
    if not isinstance(value, dict):
        fail(f"non-object YAML document in {source}")
    # A List is an object, not permission to unpack and install its contents.
    return [value]


def parse_documents(payload: bytes, source: str) -> list[dict[str, Any]]:
    try:
        raw_docs = yaml.load_all(payload, Loader=KubernetesYamlLoader)
        docs: list[dict[str, Any]] = []
        for value in raw_docs:
            if value is not None:
                docs.extend(flatten_documents(value, source))
        return docs
    except yaml.YAMLError as error:
        fail(f"invalid YAML in {source} ({type(error).__name__})")


def check_group(group: str, accepted: set[str], source: str) -> None:
    if group not in accepted:
        fail(f"unexpected CRD API group {group!r} in {source}")


def crds_from_payload(
    payload: bytes,
    source: str,
    accepted_groups: set[str],
) -> tuple[list[dict[str, Any]], list[str]]:
    docs = parse_documents(payload, source)
    crds = [doc for doc in docs if doc.get("kind") == "CustomResourceDefinition"]
    non_crds = [doc for doc in docs if doc.get("kind") != "CustomResourceDefinition"]
    ignored = [_safe_non_crd_identity(doc) for doc in non_crds]
    if not crds:
        fail(f"upstream source contained no CRDs: {source}")

    for crd in crds:
        spec = crd.get("spec", {})
        metadata = crd.get("metadata", {})
        name = metadata.get("name")
        group = spec.get("group")
        versions = spec.get("versions", [])
        if not isinstance(name, str) or not isinstance(group, str) or not isinstance(versions, list):
            fail(f"malformed CRD in {source}")
        if crd.get("apiVersion") != "apiextensions.k8s.io/v1":
            fail(f"unsupported CRD API version for {name}: {crd.get('apiVersion')!r}")
        check_group(group, accepted_groups, source)
        storage_versions = [version for version in versions if version.get("storage") is True]
        if len(storage_versions) != 1:
            fail(f"CRD {name} must declare exactly one storage version")
        if not any(version.get("served") is True for version in versions):
            fail(f"CRD {name} declares no served version")
        conversion = spec.get("conversion") or {}
        strategy = conversion.get("strategy", "None")
        if strategy not in {"None", "Webhook"}:
            fail(f"unknown conversion strategy {strategy!r} in CRD {name}")
        if strategy == "Webhook":
            print(
                f"[conversion] CRD {name} declares a webhook; no conversion service/controller is installed; "
                "only its storage version can be tested without conversion"
            )
    return crds, ignored


_SAFE_IDENTITY = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]{0,62}")


def _safe_non_crd_identity(doc: dict[str, Any]) -> str:
    kind = doc.get("kind")
    metadata = doc.get("metadata")
    name = metadata.get("name") if isinstance(metadata, dict) else None
    safe_kind = kind if isinstance(kind, str) and _SAFE_IDENTITY.fullmatch(kind) else "<invalid-kind>"
    safe_name = name if isinstance(name, str) and _SAFE_IDENTITY.fullmatch(name) else "<invalid-name>"
    return f"{safe_kind}/{safe_name}"


def log_source(
    label: str,
    repo: str,
    release: dict[str, Any],
    source_url: str,
    digest: str,
    crds: list[dict[str, Any]],
    ignored: list[str] | None = None,
) -> None:
    names = ",".join(sorted(crd["metadata"]["name"] for crd in crds))
    omitted = sorted(ignored or [])
    suffix = f" non_crd_objects_not_installed={','.join(omitted)}" if omitted else ""
    print(
        f"[crd-source] {label} {repo}@{release['tag_name']} "
        f"published={release['published_at']} source={source_url} "
        f"sha256={digest} crd_count={len(crds)} crds={names}{suffix}"
    )


def load_asset_crds(
    label: str,
    repo: str,
    asset_name: str,
    accepted_groups: set[str],
    *,
    release: dict[str, Any] | None = None,
) -> list[dict[str, Any]]:
    release = release or latest_release(repo)
    payload, digest = release_asset(repo, release, asset_name)
    source = f"https://github.com/{repo}/releases/download/{release['tag_name']}/{asset_name}"
    crds, ignored = crds_from_payload(
        payload,
        source,
        accepted_groups,
    )
    log_source(label, repo, release, source, digest, crds, ignored)
    return crds


def load_raw_crds(
    label: str,
    repo: str,
    path: str,
    accepted_groups: set[str],
    *,
    release: dict[str, Any] | None = None,
    entry: dict[str, Any] | None = None,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    release = release or latest_release(repo)
    payload, digest = raw_file(repo, release["tag_name"], path, entry)
    source = f"https://raw.githubusercontent.com/{repo}/{release['tag_name']}/{path}"
    crds, ignored = crds_from_payload(payload, source, accepted_groups)
    log_source(label, repo, release, source, digest, crds, ignored)
    return release, crds


def load_cilium_crds(release: dict[str, Any] | None = None) -> list[dict[str, Any]]:
    repo = "cilium/cilium"
    release = release or latest_release(repo)
    root = CILIUM_CRD_ROOT
    pending = [root]
    yaml_entries: list[dict[str, Any]] = []
    while pending:
        directory = pending.pop()
        entries = github_json(github_contents_url(repo, directory, release["tag_name"]))
        if not isinstance(entries, list):
            fail(f"expected a GitHub file list for {repo}@{release['tag_name']}:{directory}")
        for entry in entries:
            if entry.get("type") == "dir":
                pending.append(entry["path"])
            elif entry.get("type") == "file" and entry.get("name", "").endswith(".yaml"):
                yaml_entries.append(entry)
    yaml_entries.sort(key=lambda entry: entry["path"])
    if not yaml_entries:
        fail(f"no CRD YAML files found below {repo}@{release['tag_name']}:{root}")

    crds: list[dict[str, Any]] = []
    for entry in yaml_entries:
        path = entry["path"]
        payload, digest = raw_file(repo, release["tag_name"], path, entry)
        source = f"https://raw.githubusercontent.com/{repo}/{release['tag_name']}/{path}"
        file_crds, ignored = crds_from_payload(payload, source, {"cilium.io"})
        if len(file_crds) != 1:
            fail(f"expected exactly one CRD in Cilium source file: {source}")
        log_source("Cilium", repo, release, source, digest, file_crds)
        crds.extend(file_crds)
    return crds


def fetch_official_crds(mature_releases: bool = False) -> list[dict[str, Any]]:
    resolved = resolve_mature_crd_releases() if mature_releases else None

    def crd_release(repo: str) -> dict[str, Any]:
        return resolved[repo] if resolved is not None else latest_release(repo)

    crds: list[dict[str, Any]] = []
    crds.extend(
        load_asset_crds(
            "Gateway API experimental",
            "kubernetes-sigs/gateway-api",
            "experimental-install.yaml",
            {"gateway.networking.k8s.io", "gateway.networking.x-k8s.io"},
            release=crd_release("kubernetes-sigs/gateway-api"),
        )
    )
    crds.extend(
        load_asset_crds(
            "cert-manager",
            "cert-manager/cert-manager",
            "cert-manager.crds.yaml",
            {"cert-manager.io", "acme.cert-manager.io"},
            release=crd_release("cert-manager/cert-manager"),
        )
    )
    _, eso_crds = load_raw_crds(
        "External Secrets Operator",
        "external-secrets/external-secrets",
        ESO_CRD_FILE,
        {"external-secrets.io", "generators.external-secrets.io"},
        release=crd_release("external-secrets/external-secrets"),
    )
    crds.extend(eso_crds)
    crds.extend(
        load_asset_crds(
            "Sealed Secrets",
            "bitnami/sealed-secrets",
            "controller.yaml",
            {"bitnami.com"},
            release=crd_release("bitnami/sealed-secrets"),
        )
    )

    keda_release = crd_release("kedacore/keda")
    keda_asset = f"keda-{keda_release['tag_name'].removeprefix('v')}-crds.yaml"
    keda_payload, keda_digest = release_asset("kedacore/keda", keda_release, keda_asset)
    keda_source = f"https://github.com/kedacore/keda/releases/download/{keda_release['tag_name']}/{keda_asset}"
    keda_crds, keda_ignored = crds_from_payload(
        keda_payload,
        keda_source,
        {"keda.sh", "eventing.keda.sh"},
    )
    log_source("KEDA", "kedacore/keda", keda_release, keda_source, keda_digest, keda_crds, keda_ignored)
    crds.extend(keda_crds)

    crds.extend(
        load_asset_crds(
            "Prometheus Operator",
            "prometheus-operator/prometheus-operator",
            "stripped-down-crds.yaml",
            {"monitoring.coreos.com"},
            release=crd_release("prometheus-operator/prometheus-operator"),
        )
    )
    crds.extend(load_cilium_crds(crd_release("cilium/cilium")))

    argo_repo = "argoproj/argo-cd"
    argo_files = tuple(sorted(ARGO_CRD_FILES))
    argo_release = crd_release(argo_repo)
    argo_directory = github_json(github_contents_url(argo_repo, "manifests/crds", argo_release["tag_name"]))
    if not isinstance(argo_directory, list):
        fail(f"expected a GitHub file list for {argo_repo}@{argo_release['tag_name']}:manifests/crds")
    argo_entries = {entry.get("path"): entry for entry in argo_directory if entry.get("type") == "file"}
    for path in argo_files:
        entry = argo_entries.get(path)
        if entry is None:
            fail(f"missing Argo CD CRD source at {argo_repo}@{argo_release['tag_name']}:{path}")
        _, argo_crds = load_raw_crds(
            "Argo CD",
            argo_repo,
            path,
            {"argoproj.io"},
            release=argo_release,
            entry=entry,
        )
        crds.extend(argo_crds)

    names: set[str] = set()
    for crd in crds:
        name = crd["metadata"]["name"]
        if name in names:
            fail(f"duplicate CRD name in official upstream sources: {name}")
        names.add(name)
    return crds


def fixture_crd() -> dict[str, Any]:
    """Schema for the repository's synthetic ExampleResource passthrough fixture."""
    return {
        "apiVersion": "apiextensions.k8s.io/v1",
        "kind": "CustomResourceDefinition",
        "metadata": {"name": "exampleresources.example.io"},
        "spec": {
            "group": "example.io",
            "names": {
                "kind": "ExampleResource",
                "listKind": "ExampleResourceList",
                "plural": "exampleresources",
                "singular": "exampleresource",
            },
            "scope": "Namespaced",
            "versions": [
                {
                    "name": "v1",
                    "served": True,
                    "storage": True,
                    "schema": {
                        "openAPIV3Schema": {
                            "type": "object",
                            "properties": {
                                "spec": {
                                    "type": "object",
                                    "x-kubernetes-preserve-unknown-fields": True,
                                }
                            },
                        }
                    },
                }
            ],
        },
    }


def crd_index(crds: list[dict[str, Any]]) -> dict[tuple[str, str], dict[str, Any]]:
    index: dict[tuple[str, str], dict[str, Any]] = {}
    for crd in crds:
        spec = crd["spec"]
        key = (spec["group"], spec["names"]["kind"])
        if key in index:
            fail(f"duplicate CRD group/kind {key[0]}/{key[1]}")
        index[key] = crd
    return index


def validate_custom_resource_versions(
    fixture_name: str,
    documents: list[dict[str, Any]],
    index: dict[tuple[str, str], dict[str, Any]],
) -> None:
    for doc in documents:
        api_version = doc.get("apiVersion")
        kind = doc.get("kind")
        metadata = doc.get("metadata")
        if not isinstance(api_version, str) or not isinstance(kind, str) or not isinstance(metadata, dict):
            fail(f"{fixture_name}: rendered object lacks apiVersion, kind, or metadata")
        if not (metadata.get("name") or metadata.get("generateName")):
            fail(f"{fixture_name}: {kind} object lacks metadata.name/generateName")

        group, version = api_version.split("/", 1) if "/" in api_version else ("", api_version)
        crd = index.get((group, kind))
        if crd is None:
            continue
        versions = {item["name"]: item for item in crd["spec"]["versions"]}
        requested = versions.get(version)
        if requested is None or requested.get("served") is not True:
            served = sorted(name for name, item in versions.items() if item.get("served") is True)
            fail(
                f"{fixture_name}: {kind} requests unsupported {api_version}; "
                f"CRD {crd['metadata']['name']} serves {', '.join(served)}"
            )
        storage = next(item["name"] for item in versions.values() if item.get("storage") is True)
        conversion = crd["spec"].get("conversion") or {}
        strategy = conversion.get("strategy", "None")
        if strategy == "Webhook" and version != storage:
            fail(
                f"{fixture_name}: {kind} uses {api_version}, but CRD {crd['metadata']['name']} "
                f"requires webhook conversion to storage version {storage}; no conversion webhook/controller "
                "is installed, so this fixture is not treated as a successful dry-run"
            )


def serialize_crd_bundle(crds: list[dict[str, Any]]) -> bytes:
    manifest = yaml.safe_dump_all(crds, sort_keys=False).encode("utf-8")
    round_trip = parse_documents(manifest, "serialized CRD install bundle")
    if round_trip != crds:
        fail("CRD serialization round-trip changed parsed manifest data")
    return manifest


def positive_fixtures() -> list[tuple[str, list[Path]]]:
    """Return positive fixtures from discovery (examples/ + tests/fixtures/).

    Each tuple is (stable_id, [values_paths]).
    Negative fixtures (checks.yaml with renderFailureMessage) are excluded.
    """
    fixture_list = discover_fixtures()
    fixtures: list[tuple[str, list[Path]]] = []
    excluded = 0
    for fix in fixture_list:
        checks_path = fix.get("checks")
        if checks_path:
            try:
                checks_doc = yaml.safe_load(Path(checks_path).read_text(encoding="utf-8")) or {}
            except yaml.YAMLError as exc:
                fail(f"invalid checks.yaml for {fix['id']}: {exc}")
            if not isinstance(checks_doc, dict):
                fail(f"checks.yaml for {fix['id']} must be a mapping")
            if checks_doc.get("renderFailureMessage"):
                excluded += 1
                print(f"[fixture] excluded negative example={fix['id']} (renderFailureMessage)")
                continue
        values_paths = [Path(v) for v in fix["values"]]
        fixtures.append((fix["id"], values_paths))

    if not fixtures:
        fail("no positive example fixtures found")
    print(f"[fixtures] positive={len(fixtures)} negative_excluded={excluded}")
    return fixtures


def render_fixtures(crds: list[dict[str, Any]]) -> list[Fixture]:
    if not shutil.which("helm"):
        fail("helm is not available on PATH")
    index = crd_index(crds)
    rendered: list[Fixture] = []
    for name, values_paths in positive_fixtures():
        command = ["helm", "template", "demo", str(ROOT)]
        for vf in values_paths:
            command.extend(["-f", str(vf)])
        command.extend(["--namespace", "demo-ns"])
        result = subprocess.run(
            command,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=subprocess_environment(),
            check=False,
        )
        if result.returncode:
            fail(f"helm template failed for positive example {name} (exit {result.returncode}); stderr omitted")
        documents = parse_documents(result.stdout, f"rendered example {name}")
        if not documents:
            fail(f"helm template rendered zero Kubernetes objects for positive example {name}")
        validate_custom_resource_versions(name, documents, index)

        rendered.append(Fixture(name, "demo-ns", result.stdout, documents))
    print(f"[render] preflighted positive fixture manifests={len(rendered)}")
    return rendered


def prepare_inputs(mature_releases: bool = False) -> tuple[list[dict[str, Any]], bytes, list[Fixture]]:
    """Resolve the same official CRDs and positive fixtures used by the DinD gate."""
    official = fetch_official_crds(mature_releases)
    local = fixture_crd()
    all_crds = [*official, local]
    crd_manifest = serialize_crd_bundle(all_crds)
    local_text = yaml.safe_dump(local, sort_keys=False).encode("utf-8")
    print(
        f"[crd-source] local passthrough fixture source=tests/api_dry_run.py "
        f"sha256={hashlib.sha256(local_text).hexdigest()} crd_count=1 crds=exampleresources.example.io"
    )
    fixtures = render_fixtures(all_crds)
    return all_crds, crd_manifest, fixtures


def envtest_payload(crds: list[dict[str, Any]], fixtures: list[Fixture]) -> dict[str, Any]:
    """Make an in-memory JSON handoff; callers must not log rendered values."""
    return {
        "crds": crds,
        "fixtures": [
            {
                "name": fixture.name,
                "namespace": fixture.namespace,
                "documents": fixture.documents,
            }
            for fixture in fixtures
        ],
    }


def _docker_exec_completed(
    container_id: str,
    args: list[str],
    *,
    stdin: bytes | None = None,
) -> subprocess.CompletedProcess[bytes]:
    """Run one command in the DinD container without classifying its output.

    This is the single subprocess seam for docker_exec and for the
    per-document diagnostic below; the mocked regression patches it.
    """
    command = ["docker", "exec"]
    if stdin is not None:
        command.append("-i")
    command.extend([container_id, *args])
    return subprocess.run(
        command,
        input=stdin,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=subprocess_environment(),
        check=False,
    )


def docker_exec(
    container_id: str,
    args: list[str],
    *,
    stdin: bytes | None = None,
    redact_stderr: bool = False,
) -> bytes:
    result = _docker_exec_completed(container_id, args, stdin=stdin)
    if result.returncode:
        detail = "stderr omitted to avoid logging rendered values" if redact_stderr else result.stderr.decode("utf-8", "replace").strip()
        fail(f"command in isolated DinD failed (exit {result.returncode}): {' '.join(args)}\n{detail}")
    return result.stdout


def kubectl_args(kubeconfig: str, *args: str) -> list[str]:
    return ["/usr/local/bin/kubectl", "--kubeconfig", kubeconfig, *args]


def verify_cluster(container_id: str, kubeconfig: str) -> None:
    context = docker_exec(container_id, kubectl_args(kubeconfig, "config", "current-context")).decode().strip()
    expected = "kind-uchart-api-dry-run"
    if context != expected:
        fail(f"expected isolated kind context {expected!r}, got {context!r}")
    can_create = docker_exec(
        container_id,
        kubectl_args(kubeconfig, "auth", "can-i", "create", "namespaces"),
    ).decode().strip()
    if can_create != "yes":
        fail("test kubeconfig did not authenticate with permission to create the isolated test namespace")
    print(f"[cluster] authenticated context={context}; kubeconfig is isolated inside DinD")


def apply_bundle(
    container_id: str,
    kubeconfig: str,
    crds: list[dict[str, Any]],
    manifest: bytes,
) -> set[str]:
    names = {crd["metadata"]["name"] for crd in crds}
    result = docker_exec(
        container_id,
        kubectl_args(
            kubeconfig,
            "apply",
            "--server-side",
            "--validate=strict",
            "--field-manager=universal-helm-chart-api-dry-run",
            "-f",
            "-",
            "-o",
            "name",
        ),
        stdin=manifest,
    ).decode("utf-8", "replace")
    output_lines = [line for line in result.splitlines() if line.strip()]
    if len(output_lines) != len(names):
        fail(f"CRD install output count mismatch: expected {len(names)}, got {len(output_lines)}")

    docker_exec(
        container_id,
        kubectl_args(kubeconfig, "wait", "--for=condition=Established", "--timeout=180s", "crd", "--all"),
    )
    response = docker_exec(container_id, kubectl_args(kubeconfig, "get", "crd", "-o", "json"))
    try:
        actual = json.loads(response)
    except json.JSONDecodeError as exc:
        fail(f"kubectl returned invalid CRD state JSON: {exc}")
    established = {
        item.get("metadata", {}).get("name")
        for item in actual.get("items", [])
        if any(
            condition.get("type") == "Established" and condition.get("status") == "True"
            for condition in item.get("status", {}).get("conditions", [])
        )
    }
    missing = names - established
    if missing:
        fail("CRDs did not become Established: " + ", ".join(sorted(missing)))
    print(f"[crd-install] established={len(names)} (official plus local passthrough fixture)")
    return names


def ensure_namespace(container_id: str, kubeconfig: str, namespace: str) -> None:
    present = docker_exec(
        container_id,
        kubectl_args(kubeconfig, "get", "namespace", namespace, "--ignore-not-found", "-o", "name"),
    ).decode().strip()
    if not present:
        docker_exec(container_id, kubectl_args(kubeconfig, "create", "namespace", namespace))


_VALID_KIND = re.compile(r"[A-Za-z][A-Za-z0-9]*")


def _validated_kind(doc: dict[str, Any]) -> str | None:
    """Return the kind only when it is a plain identifier safe to log.

    Rendered kinds are already type-checked by
    validate_custom_resource_versions(); re-validating here means a
    diagnostic line can never interpolate arbitrary document text
    (newlines, punctuation, or values) into the log.
    """
    kind = doc.get("kind") if isinstance(doc, dict) else None
    if isinstance(kind, str) and len(kind) <= 63 and _VALID_KIND.fullmatch(kind):
        return kind
    return None


def _categorize_dry_run_failure(returncode: int, stderr: bytes) -> str:
    """Map a failed dry-run to one fixed category; stderr is never returned.

    The raw stderr may embed rendered values, so it is inspected only
    internally and discarded. Every return value below is a literal
    from this closed set.
    """
    if returncode in {125, 126, 127}:
        # docker exec itself failed (daemon error / not executable /
        # binary missing inside DinD), not a kubectl apply verdict.
        return "executor-failed"
    text = stderr.decode("utf-8", "replace").lower()
    if "error validating" in text or "validationerror" in text or "is invalid" in text:
        return "validation-failed"
    if "not found" in text or "no kind is registered" in text or "could not find" in text:
        return "not-found"
    if "forbidden" in text:
        return "forbidden"
    if "already exists" in text:
        return "already-exists"
    if "conflict" in text or "has been modified" in text:
        return "conflict"
    return "apply-failed"


def _server_dry_run_args(kubeconfig: str, namespace: str) -> list[str]:
    return kubectl_args(
        kubeconfig,
        "apply",
        "--server-side",
        "--dry-run=server",
        "--validate=strict",
        "--field-manager=universal-helm-chart-api-dry-run",
        "--namespace",
        namespace,
        "-f",
        "-",
        "-o",
        "name",
    )


def _diagnostic_finding(index: int, doc: dict[str, Any], category: str) -> str:
    kind = _validated_kind(doc)
    if kind is None:
        return f"doc_index={index} category={category}"
    return f"doc_index={index} kind={kind} category={category}"


def _diagnose_individual_dry_runs(
    container_id: str,
    kubeconfig: str,
    fixture: Fixture,
) -> list[str]:
    """Repeat each rendered document as its own strict server dry-run.

    Returns one finding per individually failing document, built only
    from the document index, a re-validated kind, and a fixed category
    from _categorize_dry_run_failure. Raw stderr and document values
    are never included, and a failure to run a diagnostic document is
    reported as a fixed category rather than raised, so this helper
    can never mask the authoritative batch failure.
    """
    findings: list[str] = []
    args = _server_dry_run_args(kubeconfig, fixture.namespace)
    for index, doc in enumerate(fixture.documents):
        try:
            payload = yaml.safe_dump(doc, sort_keys=False).encode("utf-8")
            result = _docker_exec_completed(container_id, args, stdin=payload)
        except (OSError, subprocess.TimeoutExpired, yaml.YAMLError, TypeError, ValueError):
            findings.append(_diagnostic_finding(index, doc, "executor-unavailable"))
            continue
        if result.returncode:
            category = _categorize_dry_run_failure(result.returncode, result.stderr)
            findings.append(_diagnostic_finding(index, doc, category))
            continue
        accepted = [line for line in result.stdout.decode("utf-8", "replace").splitlines() if line.strip()]
        if len(accepted) != 1:
            findings.append(_diagnostic_finding(index, doc, "unexpected-result-count"))
    return findings


def server_dry_run(container_id: str, kubeconfig: str, fixtures: list[Fixture]) -> None:
    namespaces = {"demo-ns"}
    for fixture in fixtures:
        for doc in fixture.documents:
            namespace = doc.get("metadata", {}).get("namespace")
            if isinstance(namespace, str) and namespace:
                namespaces.add(namespace)
    for namespace in sorted(namespaces):
        ensure_namespace(container_id, kubeconfig, namespace)
    print(f"[namespace] established={len(namespaces)} names={','.join(sorted(namespaces))}")

    for fixture in fixtures:
        expected = len(fixture.documents)
        # Fixtures reaching this loop were render-preflighted and version-
        # validated in render_fixtures(); identify the fixture (flushed)
        # before its dry-run so a failure names the case in progress.
        # Neither raw stderr nor the manifest is ever printed here.
        print(
            f"[dry-run] example={fixture.name} objects={expected} "
            "mode=server,strict result=STARTED",
            flush=True,
        )
        try:
            output = docker_exec(
                container_id,
                _server_dry_run_args(kubeconfig, fixture.namespace),
                stdin=fixture.manifest,
                redact_stderr=True,
            ).decode("utf-8", "replace")
        except GateError:
            # The batch result is authoritative and stays a failure even
            # if every individual document then passes (e.g. an
            # inter-document conflict only the batch can see). The
            # diagnostic only adds, per document, a validated kind/doc
            # index and a fixed category; it never logs raw stderr or
            # rendered values, which redact_stderr=True already kept
            # out of the batch failure.
            try:
                findings = _diagnose_individual_dry_runs(container_id, kubeconfig, fixture)
            except (GateError, OSError, subprocess.TimeoutExpired, yaml.YAMLError, TypeError, ValueError):
                diagnostic = "diagnostic=unavailable category=executor-unavailable"
            else:
                if findings:
                    diagnostic = "individual dry-run failures: " + "; ".join(findings)
                else:
                    diagnostic = f"diagnostic: all {expected} individual documents passed"
            print(f"[dry-run-diagnostic] example={fixture.name} {diagnostic}", flush=True)
            fail(
                f"{fixture.name}: server dry-run failed; batch failure retained as authoritative; "
                f"stderr and manifest omitted; {diagnostic}"
            )
        accepted = [line for line in output.splitlines() if line.strip()]
        if len(accepted) != expected:
            fail(
                f"{fixture.name}: server dry-run returned {len(accepted)} resource results for "
                f"{expected} rendered objects; no manifest is treated as skipped"
            )
        kinds = ",".join(f"{kind}={count}" for kind, count in sorted(Counter(doc["kind"] for doc in fixture.documents).items()))
        print(f"[dry-run] example={fixture.name} objects={expected} kinds={kinds} mode=server,strict result=PASS")

    for namespace in sorted(namespaces):
        response = docker_exec(
            container_id,
            kubectl_args(
                kubeconfig,
                "get",
                "pods,deployments,daemonsets,statefulsets,jobs,cronjobs,services",
                "--namespace",
                namespace,
                "-o",
                "json",
            ),
        )
        try:
            resources = json.loads(response).get("items", [])
        except json.JSONDecodeError as exc:
            fail(f"kubectl returned invalid post-dry-run resource state: {exc}")
        if resources:
            fail(f"server dry-run persisted workload/service objects in namespace {namespace}")
    print("[persistence] no example workloads or Services were persisted; only CRDs and test namespaces exist")


def self_test_dry_run_diagnostic() -> None:
    """Mocked batch-failure diagnostic regression; no cluster/Docker/network.

    A sentinel value stands in for a rendered secret/password and a
    second sentinel for raw kubectl stderr detail. Both are embedded
    in the fake stderr and in document values: neither may appear in
    captured stdout or in the GateError message. The batch failure
    must remain authoritative even when every individual document
    passes on its own. A wrong implementation that leaked stderr or
    let the diagnostic override the batch verdict would fail here.
    """
    from unittest.mock import patch

    module = sys.modules[__name__]
    secret_sentinel = "sentinel-secret-value-do-not-log"
    stderr_sentinel = "sentinel-stderr-detail-do-not-log"
    invalid_kind = f"{secret_sentinel}\n{stderr_sentinel}"
    documents: list[dict[str, Any]] = [
        {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {"name": "cfg", "namespace": "demo-ns"},
            "data": {"password": secret_sentinel},
        },
        {
            "apiVersion": "batch/v1",
            "kind": "Job",
            "metadata": {"name": "job", "namespace": "demo-ns"},
            "spec": {"template": {"spec": {"containers": [{"name": "c", "image": "i", "env": [{"name": "PW", "value": secret_sentinel}]}]}}},
        },
        {
            "apiVersion": "v1",
            "kind": invalid_kind,
            "metadata": {"name": "odd", "namespace": "demo-ns"},
        },
    ]
    fixture = Fixture(
        name="compose-diagnostic",
        namespace="demo-ns",
        manifest=b"batch-manifest-sentinel",
        documents=documents,
    )
    calls: list[tuple[list[str], bytes | None]] = []
    individual_failures = {"Job", invalid_kind}

    def fake_completed(
        container_id: str,
        args: list[str],
        *,
        stdin: bytes | None = None,
    ) -> subprocess.CompletedProcess[bytes]:
        calls.append((list(args), stdin))
        if "namespace" in args and "get" in args:
            return subprocess.CompletedProcess(args, 0, stdout=b"namespace/demo-ns\n", stderr=b"")
        if stdin == fixture.manifest:
            detail = f"error validating data: {secret_sentinel} {stderr_sentinel}".encode()
            return subprocess.CompletedProcess(args, 1, stdout=b"", stderr=detail)
        if stdin is None:
            return subprocess.CompletedProcess(args, 0, stdout=b"", stderr=b"")
        doc = yaml.safe_load(stdin)
        if doc.get("kind") in individual_failures:
            if doc.get("kind") == "Job":
                detail = f"Job demo/job is invalid: {secret_sentinel} {stderr_sentinel}".encode()
            else:
                detail = f"forbidden: {secret_sentinel} {stderr_sentinel}".encode()
            return subprocess.CompletedProcess(args, 1, stdout=b"", stderr=detail)
        return subprocess.CompletedProcess(args, 0, stdout=b"one-result\n", stderr=b"")

    def run_batch() -> tuple[str, str]:
        captured = io.StringIO()
        message = ""
        with patch.object(module, "_docker_exec_completed", side_effect=fake_completed):
            with contextlib.redirect_stdout(captured):
                try:
                    server_dry_run("fake-container", "/fake/kubeconfig", [fixture])
                except GateError as exc:
                    message = str(exc)
                else:
                    fail("dry-run diagnostic regression accepted a failed batch dry-run")
        return captured.getvalue(), message

    printed, message = run_batch()
    combined = printed + message
    if secret_sentinel in combined or stderr_sentinel in combined:
        fail("dry-run diagnostic regression leaked a sentinel value or raw stderr detail")
    if "batch failure retained as authoritative" not in message:
        fail("dry-run diagnostic regression did not retain the batch failure as authoritative")
    if "doc_index=1 kind=Job category=validation-failed" not in message:
        fail("dry-run diagnostic regression did not report the failing Job by index, kind, and category")
    if "doc_index=2 category=forbidden" not in message:
        fail("dry-run diagnostic regression did not report the invalid-kind document by index and category")
    if "kind=ConfigMap" in message:
        fail("dry-run diagnostic regression reported a passing document as a failure")

    individual_calls = [
        (args, stdin)
        for args, stdin in calls
        if stdin is not None and stdin != fixture.manifest
    ]
    if len(individual_calls) != len(documents):
        fail("dry-run diagnostic regression did not repeat every document individually")
    for args, stdin in individual_calls:
        if not {"--server-side", "--dry-run=server", "--validate=strict"} <= set(args):
            fail("dry-run diagnostic regression did not use a strict server dry-run per document")
        if not isinstance(yaml.safe_load(stdin), dict):
            fail("dry-run diagnostic regression did not send a single document per diagnostic call")

    if _categorize_dry_run_failure(125, b"") != "executor-failed":
        fail("dry-run diagnostic regression misclassified an executor failure")
    if _categorize_dry_run_failure(1, f"opaque failure {secret_sentinel}".encode()) != "apply-failed":
        fail("dry-run diagnostic regression misclassified an opaque apply failure")
    if _validated_kind({"kind": invalid_kind}) is not None or _validated_kind({"kind": "Job"}) != "Job":
        fail("dry-run diagnostic regression did not validate kinds before reporting them")

    # Batch failure is authoritative even when every document passes alone.
    individual_failures.clear()
    calls.clear()
    printed, message = run_batch()
    combined = printed + message
    if secret_sentinel in combined or stderr_sentinel in combined:
        fail("dry-run diagnostic regression leaked a sentinel when all individual documents passed")
    if "batch failure retained as authoritative" not in message:
        fail("dry-run diagnostic regression let passing individual documents override the batch failure")
    if "all 3 individual documents passed" not in message:
        fail("dry-run diagnostic regression did not report that all individual documents passed")

    print("[dry-run-diagnostic-regression] per-document strict diagnostic, fixed categories, batch authoritative PASS")


def self_test_auth_boundaries() -> None:
    """Exercise token scope, redirect, and child-process boundaries without networking."""
    from unittest.mock import MagicMock, patch

    dummy_token = "dummy-token-for-auth-regression"
    metadata_url = "https://api.github.com/repos/kubernetes-sigs/gateway-api/releases/latest"
    module = sys.modules[__name__]
    opened: list[Request] = []

    def fake_open(request: Request, timeout: int) -> MagicMock:
        opened.append(request)
        response = MagicMock()
        response.__enter__.return_value = response
        response.__exit__.return_value = False
        response.geturl.return_value = request.full_url
        response.read.return_value = b"{}"
        return response

    with patch.object(sys.modules[__name__], "open_https_request", side_effect=fake_open):
        if github_json(metadata_url, token=dummy_token) != {}:
            fail("dummy-token metadata request returned an unexpected response")
        artifact_url = (
            "https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/experimental-install.yaml"
        )
        with patch.object(module, "GITHUB_API_TOKEN", dummy_token):
            read_https(artifact_url, allowed_hosts={"github.com"})
        with patch.object(module, "GITHUB_API_TOKEN", None):
            github_json(metadata_url)

        for invalid_url in (
            "https://api.github.com:443/repos/kubernetes-sigs/gateway-api/releases/latest",
            "https://api.github.com.evil.example/repos/kubernetes-sigs/gateway-api/releases/latest",
            "https://api.github.com/repos/attacker/repository/releases/latest",
            "http://api.github.com/repos/kubernetes-sigs/gateway-api/releases/latest",
        ):
            try:
                github_json(invalid_url, token=dummy_token)
            except GateError:
                continue
            fail("dummy-token regression accepted a non-canonical or non-allowlisted API URL")

    if len(opened) != 3:
        fail("dummy-token regression unexpectedly opened an invalid API URL")
    if opened[0].get_header("Authorization") != f"Bearer {dummy_token}":
        fail("dummy-token regression did not authenticate the validated GitHub metadata request")
    if opened[1].get_header("Authorization") is not None:
        fail("dummy-token regression attached GitHub credentials to a release artifact request")
    if opened[2].get_header("Authorization") is not None:
        fail("dummy-token regression changed the local anonymous metadata request behavior")

    credential_opener = MagicMock()
    with patch.object(module, "build_opener", return_value=credential_opener) as opener_factory:
        open_https_request(
            Request(metadata_url, headers={"Authorization": f"Bearer {dummy_token}"}),
            timeout=60,
        )
        handlers = opener_factory.call_args.args
        if len(handlers) != 1 or not isinstance(handlers[0], NoCredentialRedirectHandler):
            fail("dummy-token regression did not install the credential-blocking redirect handler")
        credential_opener.open.assert_called_once()

    redirected = NoCredentialRedirectHandler().redirect_request(
        Request(metadata_url, headers={"Authorization": f"Bearer {dummy_token}"}),
        None,
        302,
        "Found",
        {},
        "https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/experimental-install.yaml",
    )
    if redirected is not None:
        fail("dummy-token regression allowed an authenticated GitHub API redirect")

    with patch.dict(os.environ, {API_TOKEN_ENV: dummy_token, "GITHUB_ACTIONS": "true"}):
        consumed = take_workflow_github_token()
        child_environment = subprocess_environment()
        if consumed != dummy_token or API_TOKEN_ENV in os.environ or API_TOKEN_ENV in child_environment:
            fail("dummy-token regression found a credential in the process environment or child environment")
    with patch.dict(os.environ, {API_TOKEN_ENV: dummy_token, "GITHUB_ACTIONS": "false"}):
        if take_workflow_github_token() is not None or API_TOKEN_ENV in os.environ:
            fail("dummy-token regression did not keep non-workflow runs anonymous")

    print("[auth-regression] validated metadata only; artifact/redirect/subprocess token boundaries PASS")


def self_test_discovery_parity() -> None:
    """Verify API positive_fixtures matches shell discovery (offline, no network).

    - Calls discover_fixtures() to get the canonical fixture list.
    - Filters out negatives (renderFailureMessage in checks.yaml).
    - Calls positive_fixtures() (the API entry point).
    - Asserts identical fixture ids, values files, and checks.
    """
    # Canonical discovery (what run-tests.sh uses)
    discovered = discover_fixtures()

    # Filter to positive fixtures: no renderFailureMessage
    positive_discovered = []
    excluded_count = 0
    for fix in discovered:
        checks_path = fix.get("checks")
        if checks_path:
            try:
                checks_doc = yaml.safe_load(Path(checks_path).read_text(encoding="utf-8")) or {}
            except yaml.YAMLError as exc:
                fail(f"invalid checks.yaml for {fix['id']}: {exc}")
            if not isinstance(checks_doc, dict):
                fail(f"checks.yaml for {fix['id']} must be a mapping")
            if checks_doc.get("renderFailureMessage"):
                excluded_count += 1
                continue
        positive_discovered.append(fix)

    # API entry point (what envtest/dry-run uses)
    api_fixtures = positive_fixtures()

    # Build comparable structures
    # Discovered: (id, sorted(values), checks_path_or_None)
    disc_map = {
        fix["id"]: (fix["id"], sorted(fix["values"]), fix.get("checks"))
        for fix in positive_discovered
    }
    # API: (id, sorted(values_paths), checks_path_or_None) — positive_fixtures already excludes negatives
    api_map = {}
    for fid, values_paths in api_fixtures:
        # Find the corresponding discovery entry to get checks
        disc_entry = next((f for f in positive_discovered if f["id"] == fid), None)
        checks_path = disc_entry.get("checks") if disc_entry else None
        api_map[fid] = (fid, sorted(str(p) for p in values_paths), checks_path)

    # Assert exact match
    if set(disc_map.keys()) != set(api_map.keys()):
        missing = set(disc_map.keys()) - set(api_map.keys())
        extra = set(api_map.keys()) - set(disc_map.keys())
        if missing:
            fail(f"discovery parity: missing in API: {sorted(missing)}")
        if extra:
            fail(f"discovery parity: extra in API: {sorted(extra)}")

    for fid in sorted(disc_map.keys()):
        if disc_map[fid] != api_map[fid]:
            fail(f"discovery parity mismatch for {fid}: discovered={disc_map[fid]} api={api_map[fid]}")

    print(f"[discovery-parity] positive={len(api_fixtures)} negative_excluded={excluded_count} PASS")


def self_test_crd_bundle_filtering() -> None:
    crd = {
        "apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
        "metadata": {"name": "widgets.example.io"},
        "spec": {"group": "example.io", "names": {"kind": "Widget"},
                 "versions": [{"name": "v1", "served": True, "storage": True}]},
    }
    admission = {"apiVersion": "admissionregistration.k8s.io/v1", "kind": "ValidatingAdmissionPolicy",
                 "metadata": {"name": "policy.example"}}
    binding = {"apiVersion": "admissionregistration.k8s.io/v1", "kind": "ValidatingAdmissionPolicyBinding",
               "metadata": {"name": "binding.example"}}
    result, skipped = crds_from_payload(yaml.safe_dump_all([crd, admission, binding]).encode(), "synthetic", {"example.io"})
    if result != [crd] or skipped != ["ValidatingAdmissionPolicy/policy.example", "ValidatingAdmissionPolicyBinding/binding.example"]:
        fail("non-CRD filtering regression failed to retain only CRDs and safely identify skipped objects")
    listed = {"apiVersion": "v1", "kind": "List", "items": [crd]}
    result, skipped = crds_from_payload(yaml.safe_dump_all([listed, crd]).encode(), "synthetic", {"example.io"})
    if result != [crd] or skipped != ["List/<invalid-name>"]:
        fail("CRD filtering regression expanded a List or failed to skip it")
    for bad in (
        b"kind: [unterminated",
        yaml.safe_dump({**crd, "apiVersion": "apiextensions.k8s.io/v1beta1"}).encode(),
        yaml.safe_dump({**crd, "spec": {**crd["spec"], "group": "evil.example"}}).encode(),
        yaml.safe_dump(admission).encode(),
    ):
        try:
            crds_from_payload(bad, "synthetic", {"example.io"})
        except GateError:
            continue
        fail("CRD filtering regression accepted malformed, disallowed, or missing CRDs")
    print("[crd-bundle-filtering] non-CRDs skipped, List opaque, malformed/disallowed/missing CRDs rejected PASS")


def self_test_mature_release_selection() -> None:
    """Exercise bounded mature fallback and unchanged latest defaults offline."""
    from unittest.mock import patch

    module = sys.modules[__name__]
    now = datetime.now(timezone.utc)
    eso_repo = "external-secrets/external-secrets"
    cert_repo = "cert-manager/cert-manager"
    payload = b"synthetic cert-manager CRD asset for integrity regression only\n"
    expected_digest = hashlib.sha256(payload).hexdigest()

    def release(
        repo: str,
        tag: str,
        published: datetime,
        created: datetime,
        *,
        prerelease: bool = False,
        draft: bool = False,
    ) -> dict[str, Any]:
        return {
            "tag_name": tag,
            "draft": draft,
            "prerelease": prerelease,
            "published_at": published.isoformat().replace("+00:00", "Z"),
            "created_at": created.isoformat().replace("+00:00", "Z"),
            "html_url": f"https://github.com/{repo}/releases/tag/{tag}",
            "assets": [],
        }

    def rejected(label: str, action: Any) -> None:
        try:
            action()
        except GateError:
            return
        fail(f"mature-release regression accepted {label}")

    if len(CRD_SOURCE_REPOSITORIES) != 8 or set(CRD_SOURCE_REPOSITORIES) != OFFICIAL_REPOSITORIES:
        fail("mature-release regression did not cover the exact eight official CRD repositories")

    fresh_latest = release(
        eso_repo,
        "helm-chart-3.0.0",
        now - timedelta(hours=2),
        now - timedelta(days=1),
    )
    newest_mature = release(
        eso_repo,
        "helm-chart-2.9.0",
        now - timedelta(days=2),
        now - timedelta(days=2),
    )
    older_mature = release(
        eso_repo,
        "helm-chart-2.8.0",
        now - timedelta(days=5),
        now - timedelta(days=5),
    )
    prerelease = release(
        eso_repo,
        "helm-chart-3.1.0-rc.1",
        now - timedelta(days=3),
        now - timedelta(hours=12),
        prerelease=True,
    )
    bounded_page = [fresh_latest, older_mature, prerelease, newest_mature]
    release_list_url = f"https://api.github.com/repos/{eso_repo}/releases?per_page=100"
    validate_github_api_url(release_list_url)
    with patch.object(module, "github_json", return_value=bounded_page) as github_request:
        selected, selection = select_mature_release(eso_repo, fresh_latest, now=now)
    if selected["tag_name"] != "helm-chart-2.9.0" or selection != "mature-fallback":
        fail("mature-release regression did not choose the newest stable release past 24 hours")
    if github_request.call_args.args[0] != release_list_url:
        fail("mature-release regression used an unexpected fallback metadata endpoint")

    mature_latest = release(
        eso_repo,
        "helm-chart-2.9.1",
        now - timedelta(days=2),
        now - timedelta(days=2),
    )
    with patch.object(module, "github_json") as github_request:
        selected, selection = select_mature_release(eso_repo, mature_latest, now=now)
    if selected is not mature_latest or selection != "latest" or github_request.called:
        fail("mature-release regression unnecessarily downgraded a mature latest release")

    no_mature_page = [fresh_latest, release(eso_repo, "helm-chart-2.9.0", now - timedelta(hours=23), now - timedelta(days=2))]
    with patch.object(module, "github_json", return_value=no_mature_page):
        rejected(
            "a release list with no stable candidate at least 24 hours old",
            lambda: mature_release_from_bounded_page(
                eso_repo,
                fresh_latest,
                cutoff=now - MIN_RELEASE_AGE,
            ),
        )
    wrong_source = release("attacker/other", "helm-chart-2.9.0", now - timedelta(days=2), now - timedelta(days=2))
    with patch.object(module, "github_json", return_value=[fresh_latest, wrong_source]):
        rejected(
            "release metadata with a different repository identity",
            lambda: mature_release_from_bounded_page(
                eso_repo,
                fresh_latest,
                cutoff=now - MIN_RELEASE_AGE,
            ),
        )

    fresh_latest_with_fresh_created = release(
        eso_repo,
        "helm-chart-3.0.0",
        now - timedelta(hours=2),
        now - timedelta(hours=1),
    )
    future_created = release(
        eso_repo,
        "helm-chart-2.9.1",
        now - timedelta(days=2),
        now,
    )
    with patch.object(module, "github_json", return_value=[fresh_latest_with_fresh_created, future_created]):
        rejected(
            "a bounded release list inconsistent with the official latest endpoint",
            lambda: mature_release_from_bounded_page(
                eso_repo,
                fresh_latest_with_fresh_created,
                cutoff=now - MIN_RELEASE_AGE,
            ),
        )

    with patch.object(module, "github_json", return_value=fresh_latest) as github_request:
        rejected("a fresh default latest release", lambda: latest_release(eso_repo))
    if github_request.call_args.args[0] != f"https://api.github.com/repos/{eso_repo}/releases/latest":
        fail("mature-release regression changed the default latest release endpoint")
    if github_request.call_args.args[0] != f"https://api.github.com/repos/{eso_repo}/releases/latest":
        fail("mature-release regression changed the default latest metadata endpoint")

    expected_latest_urls = [f"https://api.github.com/repos/{repo}/releases/latest" for repo in CRD_SOURCE_REPOSITORIES]

    def mature_latest_metadata(url: str) -> dict[str, Any]:
        repo = url.removeprefix("https://api.github.com/repos/").removesuffix("/releases/latest")
        if repo not in CRD_SOURCE_REPOSITORIES or url != f"https://api.github.com/repos/{repo}/releases/latest":
            fail("mature-release regression requested a non-allowlisted metadata URL")
        return release(repo, "v1.0.0", now - timedelta(days=3), now - timedelta(days=4))

    with patch.object(module, "github_json", side_effect=mature_latest_metadata) as github_request:
        with contextlib.redirect_stdout(io.StringIO()):
            resolved = resolve_mature_crd_releases()
    actual_latest_urls = [call.args[0] for call in github_request.call_args_list]
    if actual_latest_urls != expected_latest_urls or set(resolved) != OFFICIAL_REPOSITORIES:
        fail("mature-release regression did not resolve all eight official source metadata records")

    asset_tag = "v1.21.3"
    asset_release = release(cert_repo, asset_tag, now - timedelta(days=3), now - timedelta(days=4))
    asset_release["assets"] = [{
        "name": "cert-manager.crds.yaml",
        "digest": f"sha256:{expected_digest}",
        "browser_download_url": f"https://github.com/{cert_repo}/releases/download/{asset_tag}/cert-manager.crds.yaml",
    }]
    with patch.object(module, "read_https", return_value=payload):
        _, actual_digest = release_asset(cert_repo, asset_release, "cert-manager.crds.yaml")
    if actual_digest != expected_digest:
        fail("mature-release regression did not retain the release asset SHA-256 check")
    bad_digest = copy.deepcopy(asset_release)
    bad_digest["assets"][0]["digest"] = "sha256:" + hashlib.sha256(b"different artifact bytes").hexdigest()
    with patch.object(module, "read_https", return_value=payload):
        rejected(
            "an asset whose bytes disagree with the GitHub SHA-256",
            lambda: release_asset(cert_repo, bad_digest, "cert-manager.crds.yaml"),
        )

    # Exercise raw_file's independent Git-blob SHA-1 contract with mocked
    # metadata and HTTPS bytes. This uses the real read_https validation path
    # while making no network request.
    raw_path = ESO_CRD_FILE
    raw_tag = "helm-chart-2.15.0"
    raw_payload = b""
    raw_url = f"https://raw.githubusercontent.com/{eso_repo}/{raw_tag}/{raw_path}"
    # Canonical Git empty-blob SHA-1 vector, pinned independently of raw_file's formula.
    blob_sha = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
    raw_metadata = {"type": "file", "path": raw_path, "sha": blob_sha, "download_url": raw_url}

    class MockHttpsResponse:
        def __init__(self, final_url: str, body: bytes) -> None:
            self.final_url = final_url
            self.body = body

        def __enter__(self) -> "MockHttpsResponse":
            return self

        def __exit__(self, *args: Any) -> None:
            return None

        def geturl(self) -> str:
            return self.final_url

        def read(self, _limit: int) -> bytes:
            return self.body

    with patch.object(module, "read_https", return_value=raw_payload) as mocked_read:
        actual_payload, raw_digest = raw_file(eso_repo, raw_tag, raw_path, raw_metadata)
        mocked_read.assert_called_once_with(
            raw_url,
            allowed_hosts={"raw.githubusercontent.com"},
            expected_final_path=f"/{eso_repo}/{raw_tag}/{raw_path}",
        )
    if actual_payload != raw_payload or raw_digest != hashlib.sha256(raw_payload).hexdigest():
        fail("mature-release regression did not accept matching Git blob identity")

    mismatched_metadata = {**raw_metadata, "sha": "0" * 40}
    try:
        with patch.object(module, "read_https", return_value=raw_payload):
            raw_file(eso_repo, raw_tag, raw_path, mismatched_metadata)
    except GateError as exc:
        if str(exc) != f"Git blob SHA-1 mismatch for {eso_repo}@{raw_tag}:{raw_path}":
            fail("mature-release regression returned an unexpected raw blob mismatch category")
    else:
        fail("mature-release regression accepted raw bytes with a mismatched Git blob ID")

    for bad_url, description in (
        (f"https://raw.example.com/{eso_repo}/{raw_tag}/{raw_path}", "invalid raw host"),
        (f"https://raw.githubusercontent.com/{eso_repo}/{raw_tag}/unexpected.yaml", "invalid raw path"),
    ):
        invalid_metadata = {**raw_metadata, "download_url": bad_url}
        with patch.object(module, "open_https_request") as opened:
            try:
                raw_file(eso_repo, raw_tag, raw_path, invalid_metadata)
            except GateError as exc:
                if str(exc) != f"unexpected GitHub source metadata for {eso_repo}@{raw_tag}:{raw_path}":
                    fail(f"{description} returned an unexpected sanitized GateError")
            else:
                fail(f"{description} was accepted")
            opened.assert_not_called()

    # CLI mode acceptance and consistent propagation, without Docker/network.
    from unittest.mock import Mock

    for mode_args in (
        ["--prepare-json"],
        ["--preflight-only"],
        ["--dind-container", "synthetic"],
    ):
        prepared = Mock(return_value=([], b"", []))
        with (
            patch.object(sys, "argv", [__file__, "--mature-releases", *mode_args]),
            patch.object(module, "prepare_inputs", prepared),
            patch.object(module, "verify_cluster"),
            patch.object(module, "apply_bundle"),
            patch.object(module, "server_dry_run"),
            contextlib.redirect_stdout(io.StringIO()),
            contextlib.redirect_stderr(io.StringIO()),
        ):
            if main() != 0:
                fail(f"mature-release regression rejected CLI mode {mode_args}")
        if prepared.call_args.args != (True,):
            fail(f"mature-release option was not propagated in mode {mode_args}")

    default_prepare = Mock(return_value=([], b"", []))
    with (
        patch.object(sys, "argv", [__file__, "--preflight-only"]),
        patch.object(module, "prepare_inputs", default_prepare),
        contextlib.redirect_stdout(io.StringIO()),
    ):
        if main() != 0 or default_prepare.call_args.args != (False,):
            fail("mature-release regression changed the default latest preflight path")

    print("[mature-release-regression] CLI modes, eight-source bounded metadata, newest mature fallback, age, identity, asset digest, raw Git blob ID and latest-default guards PASS (synthetic metadata only)")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dind-container", help="GitHub Actions DinD service container ID; required for a real API dry-run")
    parser.add_argument("--kubeconfig", default=KUBECONFIG, help="kubeconfig path inside the DinD service container")
    parser.add_argument(
        "--self-test-auth",
        action="store_true",
        help="run the offline dummy-token credential-boundary regression",
    )
    parser.add_argument(
        "--self-test-dry-run-diagnostic",
        action="store_true",
        help="run the offline mocked per-document dry-run diagnostic regression",
    )
    parser.add_argument(
        "--self-test-discovery-parity",
        action="store_true",
        help="run the offline API vs shell discovery parity check",
    )
    parser.add_argument("--self-test-crd-bundle-filtering", action="store_true", help="run offline CRD bundle filtering regressions")
    parser.add_argument(
        "--self-test-mature-releases",
        action="store_true",
        help="run offline mature-release selection, identity, age, and digest regressions",
    )
    parser.add_argument(
        "--prepare-json",
        action="store_true",
        help="emit verified positive fixtures and official CRDs as JSON for the Go envtest runner",
    )
    parser.add_argument(
        "--mature-releases",
        action="store_true",
        help="local envtest-only fallback to the newest stable CRD releases at least 24 hours old",
    )
    parser.add_argument(
        "--preflight-only",
        action="store_true",
        help="fetch/verify CRDs and render/check fixtures without any Docker or Kubernetes calls",
    )
    args = parser.parse_args()

    if args.self_test_auth:
        if args.preflight_only or args.dind_container or args.self_test_dry_run_diagnostic or args.prepare_json:
            parser.error("--self-test-auth cannot be combined with other modes")
        self_test_auth_boundaries()
        return 0
    if args.self_test_dry_run_diagnostic:
        if args.preflight_only or args.dind_container or args.prepare_json:
            parser.error("--self-test-dry-run-diagnostic cannot be combined with other modes")
        self_test_dry_run_diagnostic()
        return 0
    if args.self_test_discovery_parity:
        if args.preflight_only or args.dind_container or args.prepare_json or args.self_test_auth or args.self_test_dry_run_diagnostic:
            parser.error("--self-test-discovery-parity cannot be combined with other modes")
        self_test_discovery_parity()
        return 0
    if args.self_test_crd_bundle_filtering:
        if args.preflight_only or args.dind_container or args.prepare_json:
            parser.error("--self-test-crd-bundle-filtering cannot be combined with execution modes")
        self_test_crd_bundle_filtering()
        return 0
    if args.self_test_mature_releases:
        if args.preflight_only or args.dind_container or args.prepare_json or args.self_test_auth or args.self_test_dry_run_diagnostic or args.self_test_discovery_parity:
            parser.error("--self-test-mature-releases cannot be combined with other modes")
        self_test_mature_release_selection()
        return 0
    if args.prepare_json:
        if args.preflight_only or args.dind_container:
            parser.error("--prepare-json cannot be combined with --preflight-only or --dind-container")
        try:
            # Keep source/render progress out of the machine-readable payload.
            # The Go runner captures the JSON in memory and never logs object values.
            with contextlib.redirect_stdout(sys.stderr):
                crds, _, fixtures = prepare_inputs(args.mature_releases)
            json.dump(envtest_payload(crds, fixtures), sys.stdout, separators=(",", ":"), default=str, allow_nan=False)
            sys.stdout.write("\n")
            return 0
        except (GateError, OSError, subprocess.TimeoutExpired, TypeError, ValueError) as exc:
            print(f"[api-dry-run] FAIL: {exc}", file=sys.stderr)
            return 1
    if args.preflight_only and args.dind_container:
        parser.error("--preflight-only cannot be combined with --dind-container")
    if not args.preflight_only and not args.dind_container:
        parser.error("--dind-container is required unless --preflight-only is set")

    try:
        if not args.preflight_only:
            verify_cluster(args.dind_container, args.kubeconfig)
        all_crds, crd_manifest, fixtures = prepare_inputs(args.mature_releases)
        if args.preflight_only:
            print("[preflight] complete; no Docker, kubeconfig, cluster, namespace, or API calls were used")
            return 0

        apply_bundle(args.dind_container, args.kubeconfig, all_crds, crd_manifest)
        server_dry_run(args.dind_container, args.kubeconfig, fixtures)
        print(f"[api-dry-run] ALL POSITIVE FIXTURES PASSED count={len(fixtures)}")
        return 0
    except (GateError, OSError, subprocess.TimeoutExpired) as exc:
        print(f"[api-dry-run] FAIL: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
