#!/usr/bin/env python3
"""Discover test fixtures for the universal-helm-chart harness.

Scans roots (``examples/`` and, when present, ``tests/fixtures/``)
recursively and assigns every discovered case a stable, path-based id.

Discovery is convention-based: no example directory needs to be edited.

Conventions
-----------
* Single-file fixture: a directory containing ``values.yaml``.
    id        = relative path from the chart root (e.g. ``web-app``)
    values    = [values.yaml]
    checks    = checks.yaml if present, else null
* Multifile overlay case: a directory with no ``values.yaml`` but with
  ``values-base.yaml`` plus one or more ``values-<name>.yaml`` files
  (e.g. ``examples/same-app-overlays``).
    base:     id = ``<relpath>/base``, values = [values-base.yaml],
              checks = checks-base.yaml if present
    overlay <name>: id = ``<relpath>/<name>``,
      values = [values-base.yaml, values-<name>.yaml],
      checks = checks-<name>.yaml if present

Usage
-----
    python3 tests/_discover_fixtures.py [root ...]   # prints a JSON array

Each entry: {id, dir, values, checks}
"""

from __future__ import annotations

import json
import sys
from pathlib import Path


def _overlay_names(directory: Path) -> list[str]:
    """Return sorted overlay names for values-<name>.yaml files (excl. base)."""
    names = []
    for entry in directory.iterdir():
        if (
            entry.is_file()
            and entry.name.startswith("values-")
            and entry.name.endswith(".yaml")
        ):
            name = entry.name[len("values-"):-len(".yaml")]
            if name and name != "base":
                names.append(name)
    return sorted(names)


def discover_fixtures(*roots: str) -> list[dict]:
    """Return fixture descriptors for the given roots (default: examples + tests/fixtures)."""
    chart_root = Path(__file__).resolve().parents[1]
    if not roots:
        roots = ("examples", "tests/fixtures")
    resolved_roots = []
    for root in roots:
        root_path = Path(root)
        if not root_path.is_absolute():
            root_path = chart_root / root_path
        resolved_roots.append(root_path)

    seen: set[str] = set()
    fixtures: list[dict] = []

    for root in resolved_roots:
        if not root.is_dir():
            continue
        for directory in sorted(root.rglob("*")):
            if not directory.is_dir():
                continue
            try:
                rel = directory.relative_to(chart_root).as_posix()
            except ValueError:
                # Directory is outside the chart root; skip defensively.
                continue
            if rel in seen:
                continue

            values_yaml = directory / "values.yaml"
            values_base = directory / "values-base.yaml"

            if values_yaml.is_file():
                seen.add(rel)
                checks = directory / "checks.yaml"
                fixtures.append(
                    {
                        "id": rel,
                        "dir": str(directory),
                        "values": [str(values_yaml)],
                        "checks": str(checks) if checks.is_file() else None,
                    }
                )
            elif values_base.is_file() and _overlay_names(directory):
                seen.add(rel)
                # Base overlay case (values-base.yaml alone).
                checks = directory / "checks-base.yaml"
                fixtures.append(
                    {
                        "id": f"{rel}/base",
                        "dir": str(directory),
                        "values": [str(values_base)],
                        "checks": str(checks) if checks.is_file() else None,
                    }
                )
                # One case per environment overlay.
                for name in _overlay_names(directory):
                    overlay_id = f"{rel}/{name}"
                    seen.add(overlay_id)
                    overlay_values = directory / f"values-{name}.yaml"
                    overlay_checks = directory / f"checks-{name}.yaml"
                    fixtures.append(
                        {
                            "id": overlay_id,
                            "dir": str(directory),
                            "values": [str(values_base), str(overlay_values)],
                            "checks": str(overlay_checks)
                            if overlay_checks.is_file()
                            else None,
                        }
                    )
    return fixtures


def main() -> int:
    roots = sys.argv[1:]
    print(json.dumps(discover_fixtures(*roots), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
