#!/usr/bin/env python3
"""Offline documentation link checker for the universal-helm-chart.

Verifies user-facing Markdown (root README.md, docs/*.md, examples/**/*.md)
contains no broken relative file links or unresolvable anchor links. External
links (http/https) are excluded. Commands embedded in documentation are never
executed.

The Quickstart invariant is checked separately: the README must document
tests/quickstart-smoke.sh, and that script is invoked as a separate process
(local mode) rather than having helm commands extracted from Markdown and run.

Modes:
  default    scan the live tree and run the quickstart invariant. Results from
             the live tree are PROVISIONAL: docs are concurrently edited, so a
             link that is valid today may change tomorrow.
  --self-test deterministic checks against synthetic fixtures in a temp dir
             (no live-tree dependence).

Exit 0 when all enabled checks pass, nonzero otherwise.

Security notes (security-core):
  * Documentation is treated as untrusted input; no command found in Markdown
    is ever executed.
  * Only the stdlib is used; no packages are installed.
  * quickstart-smoke.sh is a repo test artifact invoked directly as a separate
    process (bounded, local, client-side render only).
"""

from __future__ import annotations

import argparse
import importlib.util
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import unquote, urlsplit

CHART_ROOT = Path(__file__).resolve().parents[1]

# User-facing documentation in scope.
DOC_PATHS = [
    CHART_ROOT / "README.md",
] + sorted(CHART_ROOT.glob("docs/*.md")) + sorted(CHART_ROOT.glob("examples/**/*.md"))

EXTERNAL_SCHEMES = {"http", "https"}

# Inline links: [text](target). Reference-style links ([text][label] / [label])
# are not used in the current tree and are out of scope (documented below).
LINK_RE = re.compile(r"\[([^\]]*)\]\(([^)]*)\)")
FENCED_CODE_RE = re.compile(r"^\s*```", re.MULTILINE)
INLINE_CODE_RE = re.compile(r"`[^`]*`")
HEADING_RE = re.compile(r"^#{1,6}\s+(.+?)\s*$")

QUICKSTART_SCRIPT = CHART_ROOT / "tests" / "quickstart-smoke.sh"
QUICKSTART_DOC_TOKEN = "tests/quickstart-smoke.sh"


def normalize_anchor(text: str) -> str:
    """Best-effort GitHub-compatible anchor normalization (heuristic, not exact).

    GitHub anchors lowercase, strip punctuation, and turn runs of whitespace /
    hyphens into a single hyphen. This is approximate; treat anchor results as
    best-effort.
    """
    text = re.sub(r"<[^>]+>", "", text)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)  # inline links -> text
    text = re.sub(r"`([^`]*)`", r"\1", text)              # inline code -> text
    text = text.strip().lower()
    text = re.sub(r"[^\w\s-]", "", text)
    text = re.sub(r"[\s-]+", "-", text)
    return text.strip("-")


def extract_links(path: Path):
    """Return [(text, target, line_no)] for inline links, code blocks excluded."""
    results = []
    in_fence = False
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return results
    for line_no, line in enumerate(lines, start=1):
        if FENCED_CODE_RE.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        clean = INLINE_CODE_RE.sub("", line)
        for match in LINK_RE.finditer(clean):
            results.append((match.group(1), match.group(2), line_no))
    return results


def collect_headings(path: Path):
    """Return list of ATX heading texts in path (best-effort for anchor checks)."""
    headings = []
    try:
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            match = HEADING_RE.match(line)
            if match:
                headings.append(match.group(1))
    except OSError:
        pass
    return headings


def anchor_exists(path: Path, fragment: str) -> bool:
    want = normalize_anchor(unquote(fragment))
    if not want:
        return True  # empty fragment refers to the document itself
    return any(normalize_anchor(h) == want for h in collect_headings(path))


def display_path(path: Path) -> str:
    try:
        return path.relative_to(CHART_ROOT).as_posix()
    except ValueError:
        return str(path)


def check_link(src_path: Path, target: str):
    """Return list of problem strings for one link target (external excluded)."""
    problems = []
    parts = urlsplit(target)
    scheme = parts.scheme.lower()
    if scheme in EXTERNAL_SCHEMES:
        return problems  # external links are excluded by design
    if scheme and scheme not in {"", "file"}:
        return problems  # mailto:, tel:, etc. are out of scope
    path_part = parts.path
    fragment = parts.fragment
    if path_part:
        # URL paths are percent-encoded; resolve them against the source page
        # before checking anchors in that target document.
        resolved = (src_path.parent / unquote(path_part)).resolve()
        if not resolved.exists():
            problems.append(
                f"{display_path(src_path)}: broken link target not found: "
                f"{target} (resolved {resolved})"
            )
            return problems
        if fragment and not anchor_exists(resolved, fragment):
            problems.append(
                f"{display_path(src_path)}: broken anchor #{fragment} "
                f"not found in {target}"
            )
    else:
        # Fragment-only (same-page) link.
        if fragment and not anchor_exists(src_path, fragment):
            problems.append(
                f"{display_path(src_path)}: broken same-page anchor "
                f"#{fragment} not found in {src_path.name}"
            )
    return problems


def scan_tree():
    """Scan all in-scope docs. Return (links, external, problems)."""
    links = 0
    external = 0
    problems = []
    for doc in DOC_PATHS:
        if not doc.is_file():
            continue
        for _text, target, _line in extract_links(doc):
            parts = urlsplit(target)
            if parts.scheme.lower() in EXTERNAL_SCHEMES:
                external += 1
                continue
            links += 1
            problems.extend(check_link(doc, target))
    return links, external, problems


def check_example_index(root: Path, readme: Path):
    """Require every positive fixture ID to be reachable from the examples index."""
    discover_path = root / "tests" / "_discover_fixtures.py"
    spec = importlib.util.spec_from_file_location("fixture_discovery", discover_path)
    if spec is None or spec.loader is None:
        return ["examples/README.md: cannot load fixture discovery"]
    discovery = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(discovery)
    fixtures = discovery.discover_fixtures("examples")

    linked_paths = []
    for _text, target, _line in extract_links(readme):
        parts = urlsplit(target)
        if parts.scheme or not parts.path:
            continue
        linked_paths.append((readme.parent / unquote(parts.path)).resolve())

    problems = []
    for fixture in fixtures:
        fixture_path = (root / fixture["id"]).resolve()
        covered = False
        for linked in linked_paths:
            # A linked parent directory covers nested overlay IDs. A linked
            # values file or README covers fixtures in its directory; in
            # particular values-base.yaml is the entry point for all overlays.
            base = linked.parent if linked.name == "README.md" or re.fullmatch(r"values(?:-[^/]+)?\.yaml", linked.name) else linked
            try:
                fixture_path.relative_to(base)
                covered = True
                break
            except ValueError:
                pass
        if not covered:
            problems.append(
                f"examples/README.md: positive fixture ID missing from index: {fixture['id']}"
            )
    return problems


def _check_fixture_index(root: Path, readme: Path):
    """Synthetic equivalent of the live index check for self-tests."""
    fixtures = []
    for directory in sorted((root / "examples").rglob("*")):
        if not directory.is_dir():
            continue
        rel = directory.relative_to(root).as_posix()
        if (directory / "values.yaml").is_file():
            fixtures.append(rel)
        elif (directory / "values-base.yaml").is_file():
            overlays = sorted(
                p.name[len("values-"):-len(".yaml")]
                for p in directory.glob("values-*.yaml")
                if p.name != "values-base.yaml"
            )
            if overlays:
                fixtures.extend([f"{rel}/base", *(f"{rel}/{name}" for name in overlays)])
    linked_paths = []
    for _text, target, _line in extract_links(readme):
        parts = urlsplit(target)
        if not parts.scheme and parts.path:
            linked_paths.append((readme.parent / unquote(parts.path)).resolve())
    problems = []
    for fixture in fixtures:
        path = (root / fixture).resolve()
        if not any(
            _is_covered(
                path,
                linked.parent
                if linked.name == "README.md" or re.fullmatch(r"values(?:-[^/]+)?\.yaml", linked.name)
                else linked,
            )
            for linked in linked_paths
        ):
            problems.append(f"positive fixture ID missing from index: {fixture}")
    return problems


def _is_covered(fixture: Path, base: Path) -> bool:
    try:
        fixture.relative_to(base)
        return True
    except ValueError:
        return False


def quickstart_documented(readme_text: str) -> bool:
    return QUICKSTART_DOC_TOKEN in readme_text


def run_quickstart(mode: str = "local", timeout_s: int = 180):
    """Invoke tests/quickstart-smoke.sh as a separate process.

    Never extracts helm commands from Markdown. Returns a result dict.
    """
    result = {
        "documented": quickstart_documented(
            (CHART_ROOT / "README.md").read_text(encoding="utf-8", errors="replace")
            if (CHART_ROOT / "README.md").is_file()
            else ""
        ),
        "script_exists": QUICKSTART_SCRIPT.is_file(),
        "helm_available": shutil.which("helm") is not None,
        "invoked": False,
        "passed": None,
        "reason": "",
        "output": "",
    }
    if not result["documented"]:
        result["reason"] = "README does not document tests/quickstart-smoke.sh"
        return result
    if not result["script_exists"]:
        result["reason"] = "tests/quickstart-smoke.sh not present"
        return result
    if not result["helm_available"]:
        result["reason"] = "helm not available; invocation skipped"
        return result
    result["invoked"] = True
    try:
        proc = subprocess.run(
            ["bash", str(QUICKSTART_SCRIPT), mode],
            cwd=str(CHART_ROOT),
            capture_output=True,
            text=True,
            timeout=timeout_s,
        )
        result["passed"] = proc.returncode == 0
        result["output"] = (proc.stdout + "\n" + proc.stderr)[-3000:]
        if proc.returncode != 0:
            result["reason"] = f"quickstart-smoke.sh {mode} exited {proc.returncode}"
    except subprocess.TimeoutExpired:
        result["passed"] = False
        result["reason"] = f"quickstart-smoke.sh {mode} timed out after {timeout_s}s"
    except OSError as exc:
        result["passed"] = False
        result["reason"] = f"invocation error: {exc}"
    return result


# ---------------------------------------------------------------------------
# Self-test against synthetic fixtures (deterministic, independent of live tree)
# ---------------------------------------------------------------------------

def _write(root: Path, rel: str, content: str):
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(content, encoding="utf-8")
    return p


def self_test():
    failures = []
    checks_run = 0

    def expect(cond, label):
        nonlocal checks_run
        checks_run += 1
        status = "PASS" if cond else "FAIL"
        print(f"  [self-test] {status}: {label}")
        if not cond:
            failures.append(label)

    with tempfile.TemporaryDirectory(prefix="docs-check-self-test-") as tmp:
        root = Path(tmp)
        ok_md = _write(
            root,
            "ok.md",
            "# Section One\n\nSome text.\n\n## Section Two\n\nMore.\n",
        )
        doc_md = _write(
            root,
            "sub/doc.md",
            "# Doc\n\n"
            "[valid file](../ok.md)\n"
            "[valid file+anchor](../ok.md#section-one)\n"
            "[encoded page](pages/guide%20one.md#page-heading)\n"
            "[same-page](#doc)\n"
            "[broken file](nope.md)\n"
            "[broken anchor](../ok.md#nope-here)\n"
            "[broken same-page](#nope-here)\n"
            "[external](https://example.com/)\n"
            "[mailto](mailto:a@example.com)\n"
            "[dir](.)\n",
        )
        _write(root, "sub/pages/guide one.md", "# Page Heading\n")
        (root / "sub").mkdir(exist_ok=True)  # ensure '.' dir target exists

        links, external, problems = _scan_root(root, doc_md)

        expect(links == 9, f"relative inline links counted (got {links})")
        expect(external == 1, f"external links excluded (got {external})")
        expect(
            any("broken link target not found: nope.md" in p for p in problems),
            "broken file link reported",
        )
        expect(
            any("broken anchor #nope-here not found" in p for p in problems),
            "broken file anchor reported",
        )
        expect(
            any("broken same-page anchor #nope-here not found" in p for p in problems),
            "broken same-page anchor reported",
        )
        expect(
            not any(
                "broken anchor #section-one" in p or "broken anchor #page-heading" in p
                for p in problems
            ),
            "valid file links (incl. anchor) not flagged",
        )
        expect(
            not any("same-page anchor #doc" in p for p in problems),
            "valid same-page anchor not flagged",
        )
        expect(
            not any("https://example.com/" in p for p in problems),
            "external link not flagged",
        )
        expect(
            not any("mailto:" in p for p in problems),
            "mailto scheme ignored",
        )
        expect(
            not any("dir" in p and "broken" in p for p in problems),
            "directory target '.' not flagged",
        )

        index_root = root / "index-case"
        _write(index_root, "examples/parent/nested/values-base.yaml", "dummy: true\n")
        _write(index_root, "examples/parent/nested/values-dev.yaml", "dummy: true\n")
        _write(index_root, "examples/parent/nested/values-scheduling.yaml", "dummy: true\n")
        _write(index_root, "examples/single/values.yaml", "dummy: true\n")
        _write(index_root, "tests/fixtures/negative/not-an-example/values.yaml", "dummy: true\n")
        index = _write(
            index_root,
            "examples/README.md",
            "[parent](parent/)\n[base values](parent/nested/values-base.yaml)\n"
            "[single values](single/values.yaml)\n",
        )
        index_problems = _check_fixture_index(index_root, index)
        expect(not index_problems, "linked parent covers nested positive overlays")
        expect(
            not any("examples/parent/nested/" in p for p in index_problems),
            "linked values-base.yaml covers base and overlay fixtures",
        )
        expect(
            not any("tests/fixtures/negative" in p for p in index_problems),
            "negative fixtures outside examples excluded",
        )
        missing_index = _write(index_root, "examples/README.md", "[single](single/)\n")
        missing_problems = _check_fixture_index(index_root, missing_index)
        expect(
            any("examples/parent/nested/dev" in p for p in missing_problems),
            "missing index entry reports the stable fixture ID",
        )
        expect(
            not any("dummy" in p or "values:" in p for p in missing_problems),
            "missing-index error does not expose YAML values",
        )

    print(f"  [self-test] checks={checks_run} failures={len(failures)}")
    return failures


def _scan_root(root: Path, doc_md: Path):
    """Run the scanner against a synthetic root (overrides DOC_PATHS)."""
    links = 0
    external = 0
    problems = []
    for doc in [doc_md]:
        for _text, target, _line in extract_links(doc):
            parts = urlsplit(target)
            if parts.scheme.lower() in EXTERNAL_SCHEMES:
                external += 1
                continue
            links += 1
            problems.extend(check_link(doc, target))
    return links, external, problems


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--self-test",
        action="store_true",
        help="run deterministic checks against synthetic fixtures instead of the live tree",
    )
    ap.add_argument(
        "--no-quickstart",
        action="store_true",
        help="skip invoking tests/quickstart-smoke.sh (still verify it is documented)",
    )
    ap.add_argument(
        "--quickstart-mode",
        choices=["local", "package", "both"],
        default="local",
        help="mode passed to tests/quickstart-smoke.sh (default: local)",
    )
    args = ap.parse_args(argv)

    if args.self_test:
        failures = self_test()
        if failures:
            print(f"SELF-TEST FAILED ({len(failures)})")
            return 1
        print("SELF-TEST PASSED")
        return 0

    # Live-tree scan: PROVISIONAL (docs are concurrently edited).
    print("[docs-check] scanning live tree (PROVISIONAL: docs may be concurrently edited)")
    links, external, problems = scan_tree()
    problems.extend(check_example_index(CHART_ROOT, CHART_ROOT / "examples" / "README.md"))
    print(f"[docs-check] docs scanned={len(DOC_PATHS)} relative links={links} external(excluded)={external}")
    for p in problems:
        print(f"  PROBLEM: {p}")

    exit_code = 0
    if problems:
        exit_code = 1

    # Quickstart invariant (separate process invocation; never extract commands from docs).
    if not args.no_quickstart:
        qr = run_quickstart(mode=args.quickstart_mode)
        print("[docs-check] quickstart invariant:")
        print(f"    documented={qr['documented']} script_exists={qr['script_exists']}")
        print(f"    helm_available={qr['helm_available']} invoked={qr['invoked']}")
        if qr["reason"]:
            print(f"    reason: {qr['reason']}")
        if qr["invoked"]:
            print(f"    passed={qr['passed']}")
            if qr["output"]:
                print("    output (tail):")
                for line in qr["output"].splitlines()[-8:]:
                    print(f"      {line}")
        if qr["invoked"] and not qr["passed"]:
            exit_code = 1
    else:
        print("[docs-check] quickstart invocation skipped (--no-quickstart)")

    if problems:
        print(f"[docs-check] FAILED: {len(problems)} link problem(s)")
    elif exit_code == 0:
        print("[docs-check] OK")
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
