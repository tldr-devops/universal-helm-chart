#!/usr/bin/env python3
"""Parse YAML fenced blocks in user-facing Markdown; never execute them.

This checks YAML syntax only. It does not render Helm charts or validate
Kubernetes APIs/schemas. Expected-failure fences are excluded and reported.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tempfile
from pathlib import Path
from contextlib import redirect_stdout
from io import StringIO

import yaml

ROOT = Path(__file__).resolve().parents[1]
OPEN = re.compile(r"^\s*(`{3,}|~{3,})\s*([^\s`]*)?.*$")
YAML_LABELS = {"yaml", "yml", "yaml-invalid", "yaml-expected-failure"}
EXPECTED_FAILURE = {"yaml-invalid", "yaml-expected-failure"}


class DuplicateKeyError(yaml.constructor.ConstructorError):
    """Duplicate mapping key, deliberately carrying no source value text."""


class UniqueKeySafeLoader(yaml.SafeLoader):
    def construct_mapping(self, node, deep=False):
        if isinstance(node, yaml.MappingNode):
            self.flatten_mapping(node)
            seen = set()
            for key_node, _ in node.value:
                key = self.construct_object(key_node, deep=deep)
                try:
                    duplicate = key in seen
                    seen.add(key)
                except TypeError:
                    # Preserve SafeLoader's normal behavior for unhashable keys.
                    continue
                if duplicate:
                    raise DuplicateKeyError(
                        "while constructing a mapping", node.start_mark,
                        "duplicate key", key_node.start_mark,
                    )
        return super().construct_mapping(node, deep=deep)


def load_all(text: str):
    return list(yaml.load_all(text, Loader=UniqueKeySafeLoader))


def markdown_files(root: Path) -> list[Path]:
    paths = [root / "README.md"]
    paths.extend(sorted((root / "docs").rglob("*.md")))
    paths.extend(sorted((root / "examples").rglob("README.md")))
    return [p for p in paths if p.is_file()]


def fences(text: str):
    """Yield (fence number, info label, body), counting YAML fences only."""
    active = None
    blocks = []
    number = 0
    for line in text.splitlines():
        if active is None:
            match = OPEN.match(line)
            if match and match.group(2):
                marker, info = match.group(1), match.group(2).lower()
                label = info.split("{", 1)[0].strip()
                if label in YAML_LABELS:
                    number += 1
                    active = (marker[0], len(marker), label, number, [])
        elif line.lstrip().startswith(active[0] * active[1]):
            blocks.append((active[3], active[2], "\n".join(active[4])))
            active = None
        else:
            active[4].append(line)
    if active is not None:
        blocks.append((active[3], active[2], "\n".join(active[4])))
    return blocks


def parser_message(exc: yaml.YAMLError) -> str:
    mark = getattr(exc, "problem_mark", None)
    where = f"line {mark.line + 1}, column {mark.column + 1}" if mark else "unknown location"
    # Never print PyYAML's problem text: it can include source contents.
    category = "duplicate YAML key" if isinstance(exc, DuplicateKeyError) else "YAML syntax error"
    return f"{category} ({where})"


def inspect(text: str, display: str, verbose: bool = True):
    errors = 0
    parsed = 0
    exclusions = 0
    for number, label, body in fences(text):
        if label in EXPECTED_FAILURE:
            exclusions += 1
            if verbose:
                print(f"[docs-yaml-check] EXCLUDED {display} fence {number}: explicit {label} label")
            continue
        try:
            load_all(body)
            parsed += 1
        except yaml.YAMLError as exc:
            errors += 1
            if verbose:
                print(f"[docs-yaml-check] FAIL {display} fence {number}: {parser_message(exc)}")
    return parsed, exclusions, errors


def self_test() -> int:
    synthetic = (
        "```yaml\nname: valid\nitems:\n  - one\n```\n"
        "```yml\nitems: [valid, yaml]\n```\n"
        "```yaml\nitems: [invalid\n```\n"
        "```yaml-invalid\nnot: [valid\n```\n"
    )
    valid, excluded, errors = inspect(synthetic, "<synthetic>", verbose=False)
    if (valid, excluded, errors) != (2, 1, 1):
        print("[docs-yaml-check] SELF-TEST FAILED: expected 2 parsed, 1 excluded, 1 syntax error")
        return 1
    nested = "root:\n  child:\n    leaf: valid\n"
    if load_all(nested) != [{"root": {"child": {"leaf": "valid"}}}]:
        print("[docs-yaml-check] SELF-TEST FAILED: nested mappings")
        return 1
    secret_value = "DO_NOT_PRINT_THIS_VALUE"
    duplicate_fence = f"```yaml\nvalue: {secret_value}\nvalue: other\n```"
    output = StringIO()
    with redirect_stdout(output):
        fence_result = inspect(duplicate_fence, "docs/sample.md", verbose=True)
    rendered = output.getvalue()
    if fence_result != (0, 0, 1) or "docs/sample.md" not in rendered or secret_value in rendered:
        print("[docs-yaml-check] SELF-TEST FAILED: duplicate Markdown fence redaction")
        return 1
    with tempfile.TemporaryDirectory() as temporary:
        values_path = Path(temporary) / "values.yaml"
        checks_path = Path(temporary) / "checks.yaml"
        values_path.write_text(f"value: {secret_value}\nvalue: other\n", encoding="utf-8")
        checks_path.write_text("checks:\n  nested:\n    field: valid\n", encoding="utf-8")
        output = StringIO()
        with redirect_stdout(output):
            file_result = inspect_yaml_file(values_path, "examples/sample/values.yaml")
            nested_result = inspect_yaml_file(checks_path, "examples/sample/checks.yaml")
        rendered = output.getvalue()
        if file_result != 1 or nested_result != 0 or "examples/sample/values.yaml" not in rendered or secret_value in rendered:
            print("[docs-yaml-check] SELF-TEST FAILED: source YAML duplicate redaction")
            return 1
    snippet_cases = [
        ({"sample": {"prefix": "chart", "body": ["apiVersion: v1"], "scope": "yaml"}}, 0),
        ([], 1),
        ({"sample": {"prefix": 3, "body": ["apiVersion: v1"], "scope": "yaml"}}, 1),
        ({"sample": {"prefix": "chart", "body": ["apiVersion: v1", 4], "scope": "yaml"}}, 1),
        ({"sample": {"prefix": "chart", "body": ["apiVersion: v1"], "scope": "helm"}}, 1),
    ]
    if any(validate_snippets(data, "<synthetic>", verbose=False) != expected
           for data, expected in snippet_cases):
        print("[docs-yaml-check] SELF-TEST FAILED: snippet validation cases")
        return 1
    print("[docs-yaml-check] SELF-TEST PASSED: duplicate-key rejection, nested YAML, and VS Code snippets")
    return 0


def validate_snippets(data, display: str, verbose: bool = True) -> int:
    """Validate VS Code snippet JSON without ever printing snippet contents."""
    errors = 0

    def fail(name: str) -> None:
        nonlocal errors
        errors += 1
        if verbose:
            print(f"[docs-yaml-check] FAIL {display} snippet {name}: invalid prefix/body/yaml scope")

    if not isinstance(data, dict):
        fail("<top-level>")
        return errors
    for name, snippet in data.items():
        valid = isinstance(snippet, dict)
        prefix = snippet.get("prefix") if valid else None
        body = snippet.get("body") if valid else None
        scope = snippet.get("scope") if valid else None
        valid = (valid and isinstance(prefix, str) and bool(prefix.strip())
                 and (isinstance(body, str) or
                      (isinstance(body, list) and all(isinstance(line, str) for line in body)))
                 and isinstance(scope, str) and "yaml" in {part.strip() for part in scope.split(",")})
        if not valid:
            fail(str(name))
    return errors


def inspect_snippet_file(path: Path, display: str) -> int:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        print(f"[docs-yaml-check] FAIL {display} snippet <file>: invalid JSON ({type(exc).__name__})")
        return 1
    return validate_snippets(data, display)


def inspect_yaml_file(path: Path, display: str) -> int:
    try:
        load_all(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError) as exc:
        print(f"[docs-yaml-check] FAIL {display}: unable to read YAML ({type(exc).__name__})")
        return 1
    except yaml.YAMLError as exc:
        print(f"[docs-yaml-check] FAIL {display}: {parser_message(exc)}")
        return 1
    return 0


def source_yaml_files(root: Path) -> list[Path]:
    paths = [root / "Chart.yaml", root / "values.yaml"]
    for pattern in (
        "examples/**/*.yaml", "tests/fixtures/negative/**/*.yaml",
        "tests/envtest/**/*.yaml", ".github/workflows/*.yml",
    ):
        paths.extend(root.glob(pattern))
    # Existing YAML test metadata, excluding generated output/cache trees.
    paths.extend(root.glob("tests/**/*.yaml"))
    paths.extend(root.glob("tests/**/*.yml"))
    return sorted({p for p in paths if p.is_file() and not {".out", "cache"}.intersection(p.parts)})


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="test synthetic fenced samples without filesystem mutation")
    args = parser.parse_args(argv)
    if args.self_test:
        return self_test()

    print("[docs-yaml-check] syntax parsing only; no Helm render or Kubernetes API/schema validation")
    docs = markdown_files(ROOT)
    total = excluded = errors = 0
    for path in docs:
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError) as exc:
            print(f"[docs-yaml-check] FAIL {path.relative_to(ROOT)}: unable to read Markdown ({type(exc).__name__})")
            errors += 1
            continue
        parsed, skipped, failed = inspect(text, path.relative_to(ROOT).as_posix())
        total += parsed
        excluded += skipped
        errors += failed
    snippets = sorted((ROOT / "docs" / "assets").glob("*.code-snippets"))
    for path in snippets:
        errors += inspect_snippet_file(path, path.relative_to(ROOT).as_posix())
    yaml_files = source_yaml_files(ROOT)
    yaml_errors = 0
    for path in yaml_files:
        yaml_errors += inspect_yaml_file(path, path.relative_to(ROOT).as_posix())
    errors += yaml_errors
    print(f"[docs-yaml-check] documents={len(docs)} YAML fences parsed={total} exclusions={excluded} source_yaml_files={len(yaml_files)} source_yaml_errors={yaml_errors} syntax_errors={errors}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
