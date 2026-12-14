#!/usr/bin/env python3
"""Fetch only pinned Linux/amd64 envtest and Helm release assets."""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import sys
import tarfile
import tempfile
from pathlib import Path, PurePosixPath
from urllib.error import URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


LOCK = Path(__file__).with_name("assets.lock.json")
MAX_ARCHIVE_BYTES = 84 * 1024 * 1024
ALLOWED_REDIRECT_HOSTS = {
    "github.com",
    "get.helm.sh",
    "release-assets.githubusercontent.com",
    "objects.githubusercontent.com",
}
EXPECTED_URLS = {
    "envtest": "https://github.com/kubernetes-sigs/controller-tools/releases/download/envtest-v1.37.0/envtest-v1.37.0-linux-amd64.tar.gz",
    "helm": "https://get.helm.sh/helm-v3.19.0-linux-amd64.tar.gz",
}
EXPECTED_VERSIONS = {"envtest": "1.37.0", "helm": "3.19.0"}


class RestrictedRedirects(HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, new_url):
        target = urlsplit(new_url)
        if target.scheme != "https" or target.hostname not in ALLOWED_REDIRECT_HOSTS or target.username or target.password:
            raise URLError("asset redirect outside the reviewed HTTPS host set")
        return super().redirect_request(request, fp, code, message, headers, new_url)


def fail(reason: str, field: str) -> None:
    print(f"[assets] FAIL reason={reason} field={field}", file=sys.stderr)
    raise SystemExit(1)


def safe_asset_url(name: str, value: object) -> str:
    url = value if isinstance(value, str) else ""
    if url != EXPECTED_URLS[name]:
        fail("UnexpectedSource", name)
    parsed = urlsplit(url)
    if parsed.scheme != "https" or parsed.hostname not in ALLOWED_REDIRECT_HOSTS or parsed.username or parsed.password:
        fail("UnexpectedSource", name)
    return url


def download(url: str, expected_digest: str, max_bytes: int, staging: Path) -> Path:
    if not re.fullmatch(r"[0-9a-f]{64}", expected_digest):
        fail("InvalidDigest", "sha256")
    if not 0 < max_bytes <= MAX_ARCHIVE_BYTES:
        fail("InvalidLimit", "max_bytes")
    request = Request(url, headers={"User-Agent": "universal-helm-chart-envtest-assets"})
    opener = build_opener(RestrictedRedirects())
    descriptor, temporary_name = tempfile.mkstemp(prefix=".asset-", dir=staging)
    temporary = Path(temporary_name)
    digest = hashlib.sha256()
    size = 0
    try:
        with os.fdopen(descriptor, "wb") as output, opener.open(request, timeout=60) as response:
            final = urlsplit(response.geturl())
            if final.scheme != "https" or final.hostname not in ALLOWED_REDIRECT_HOSTS:
                fail("UnexpectedRedirect", "source")
            while True:
                chunk = response.read(1024 * 1024)
                if not chunk:
                    break
                size += len(chunk)
                if size > max_bytes:
                    fail("SizeLimit", "asset")
                digest.update(chunk)
                output.write(chunk)
        if digest.hexdigest() != expected_digest:
            fail("DigestMismatch", "sha256")
        return temporary
    except (OSError, URLError, tarfile.TarError):
        temporary.unlink(missing_ok=True)
        fail("DownloadFailed", "asset")
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


def extract_members(archive_path: Path, destination: Path, *, expected_names: set[str], exact_path: str | None = None) -> None:
    found: set[str] = set()
    try:
        with tarfile.open(archive_path, mode="r:gz") as archive:
            for member in archive.getmembers():
                path = PurePosixPath(member.name)
                if path.is_absolute() or ".." in path.parts:
                    fail("UnsafeArchivePath", "member")
                if not member.isfile():
                    continue
                selected = member.name if exact_path else path.name
                if selected not in expected_names:
                    continue
                if selected in found:
                    fail("DuplicateArchiveMember", "member")
                source = archive.extractfile(member)
                if source is None:
                    fail("MissingArchiveData", "member")
                target = destination / ("helm" if exact_path else selected)
                with source, target.open("xb") as output:
                    shutil.copyfileobj(source, output)
                target.chmod(0o755)
                found.add(selected)
    except (OSError, tarfile.TarError):
        fail("InvalidArchive", "asset")
    if found != expected_names:
        fail("MissingArchiveMember", "asset")


def main() -> None:
    try:
        lock = json.loads(LOCK.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        fail("InvalidLock", "assets")
    if not isinstance(lock, dict) or set(lock) != {"envtest", "helm"}:
        fail("InvalidLock", "assets")

    output = Path(sys.argv[1] if len(sys.argv) > 1 else "/opt/assets")
    output.mkdir(parents=True, exist_ok=True)
    for name in ("envtest", "helm"):
        entry = lock.get(name)
        if not isinstance(entry, dict):
            fail("InvalidLock", name)
        if entry.get("version") != EXPECTED_VERSIONS[name]:
            fail("InvalidLock", name)
        url = safe_asset_url(name, entry.get("url"))
        digest = entry.get("sha256")
        maximum = entry.get("max_bytes")
        if not isinstance(digest, str) or not isinstance(maximum, int):
            fail("InvalidLock", name)
        archive = download(url, digest, maximum, output)
        try:
            if name == "envtest":
                expected = entry.get("files")
                if not isinstance(expected, list) or set(expected) != {"etcd", "kube-apiserver", "kubectl"}:
                    fail("InvalidLock", name)
                destination = output / "envtest"
                destination.mkdir(exist_ok=True)
                extract_members(archive, destination, expected_names=set(expected))
            else:
                member = entry.get("file")
                if member != "linux-amd64/helm":
                    fail("InvalidLock", name)
                destination = output / "helm"
                destination.mkdir(exist_ok=True)
                extract_members(archive, destination, expected_names={member}, exact_path=member)
        finally:
            archive.unlink(missing_ok=True)
        print(f"[assets] name={name} version={entry.get('version')} sha256={digest} verified=true")


if __name__ == "__main__":
    main()
