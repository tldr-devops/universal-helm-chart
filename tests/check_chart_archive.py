#!/usr/bin/env python3
"""Validate a packaged chart archive without extracting it."""
import sys
import tarfile
import tempfile

FORBIDDEN_COMPONENTS = {
    "tests", "docs", "examples", "plans", "tools", "make.sh",
    "verification-report.yaml", "verification-evidence.yaml", "__pycache__",
}
REQUIRED = {
    "Chart.yaml",
    "values.yaml",
    "values.schema.json",
    "templates/workloads/deployment.yaml",
}


def normalized_parts(name):
    if not name or name.startswith("/") or "\\" in name:
        return None
    parts = name.split("/")
    if any(part in ("", ".", "..") for part in parts):
        # A single trailing slash is normal for tar directory entries.
        if parts[-1:] == [""] and all(p not in ("", ".", "..") for p in parts[:-1]):
            parts.pop()
        else:
            return None
    if not parts or parts[0] != "universal-app":
        return None
    return parts[1:]


def forbidden(name):
    parts = normalized_parts(name)
    if parts is None:
        return True
    return any(
        part in FORBIDDEN_COMPONENTS
        or part.endswith(".pyc")
        or part.startswith("storage-run-")
        for part in parts
    )


def self_test():
    rejected = [
        "universal-app/templates/docs/secret", "universal-app/a/tests/x",
        "universal-app/nested/make.sh", "universal-app/lib/__pycache__/x.pyc",
        "universal-app/tmp/storage-run-abc/out", "/absolute/file",
        "universal-app/a/../b", "universal-app/a\\b",
    ]
    accepted = [
        "universal-app/Chart.yaml", "universal-app/values.yaml",
        "universal-app/values.schema.json",
        "universal-app/templates/workloads/deployment.yaml",
    ]
    assert all(forbidden(path) for path in rejected)
    assert not any(forbidden(path) for path in accepted)

    required = sorted(REQUIRED)

    def check_archive(entries, should_reject):
        with tempfile.NamedTemporaryFile(suffix=".tgz") as package:
            with tarfile.open(package.name, "w:gz") as output:
                for name in entries:
                    member = tarfile.TarInfo(name)
                    member.size = 0
                    output.addfile(member)
            try:
                validate(package.name)
            except ValueError:
                if should_reject:
                    return
                raise
            if should_reject:
                raise AssertionError("invalid archive was accepted")

    check_archive(required, should_reject=True)
    check_archive(
        [f"universal-app/{name}" for name in required]
        + ["other-root/unexpected"],
        should_reject=True,
    )
    check_archive(
        [f"universal-app/{name}" for name in required], should_reject=False
    )
    print("OK: archive validator self-test passed")


def validate(path):
    found = set()
    with tarfile.open(path, "r:*") as archive:
        for member in archive.getmembers():
            parts = normalized_parts(member.name)
            if forbidden(member.name):
                raise ValueError("unsafe or forbidden archive entry")
            if parts is not None and member.isfile():
                found.add("/".join(parts))
    missing = REQUIRED - found
    if missing:
        raise ValueError("required chart files missing")
    print("OK: chart archive contents validated")


def main(args):
    if args == ["--self-test"]:
        self_test()
        return 0
    if len(args) != 1:
        print("usage: check_chart_archive.py ARCHIVE | --self-test", file=sys.stderr)
        return 2
    try:
        validate(args[0])
    except (OSError, tarfile.TarError, ValueError):
        print("FAIL: chart archive validation failed", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
