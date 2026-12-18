#!/usr/bin/env python3
"""Generate the mechanical values-schema reference from chart inputs."""
import argparse
import json
import pathlib
import re
import sys
import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]


def parse_defaults(path):
    """Parse the complete YAML document; malformed or duplicate keys fail closed."""
    class UniqueSafeLoader(yaml.SafeLoader):
        pass

    def construct_mapping(loader, node, deep=False):
        mapping = {}
        for key_node, value_node in node.value:
            key = loader.construct_object(key_node, deep=deep)
            if key in mapping:
                raise yaml.constructor.ConstructorError(
                    "while constructing a mapping", node.start_mark,
                    f"duplicate key {key!r}", key_node.start_mark)
            mapping[key] = loader.construct_object(value_node, deep=deep)
        return mapping

    UniqueSafeLoader.add_constructor(
        yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, construct_mapping)
    with path.open(encoding="utf-8") as source:
        result = yaml.load(source, Loader=UniqueSafeLoader)
    if not isinstance(result, dict):
        raise ValueError("values.yaml must contain a mapping")
    return result


def lookup(data, path):
    node = data
    for key in path:
        if key == "[]":
            if not isinstance(node, list) or not node:
                return None, False
            node = node[0]
            continue
        if not isinstance(node, dict) or key not in node:
            return None, False
        node = node[key]
    return node, True


def markdown(value):
    if value is None:
        text = "null"
    elif isinstance(value, (dict, list)):
        text = json.dumps(value, sort_keys=True, separators=(",", ":"))
    else:
        text = json.dumps(value, ensure_ascii=False)
    return text.replace("|", "\\|").replace("\n", " ")


def sensitive_path(path):
    return bool(re.search(r"secret|token|password", ".".join(path), re.I))


def nonempty(value):
    return value is not None and value != "" and value != [] and value != {}


def sanitize(value, path):
    if sensitive_path(path) and nonempty(value):
        return "[REDACTED]"
    if path and path[-1] == "imagePullSecrets" and nonempty(value):
        return "[REDACTED]"
    if isinstance(value, dict):
        return {key: sanitize(child, path + (str(key),)) for key, child in value.items()}
    if isinstance(value, list):
        return [sanitize(child, path + ("[]",)) for child in value]
    return value


def generate(schema, defaults):
    rows = []
    def walk(node, prefix=(), required_here=False):
        props = node.get("properties", {}) if isinstance(node, dict) else {}
        if not isinstance(props, dict):
            raise ValueError("schema properties must be an object")
        if prefix == ("apps",):
            app_schema = node.get("additionalProperties", {})
            app_path = prefix + ("<name>",)
            rows.append(("`" + ".".join(app_path) + "`", "object", "—", "—",
                         app_schema.get("description", "")))
            walk(app_schema, app_path)
            return
        for key in sorted(props):
            child = props[key]
            path = prefix + (key,)
            value, found = lookup(defaults, path)
            default = "—" if not found else markdown(sanitize(value, path))
            types = child.get("type", "—")
            if isinstance(types, list):
                types = " | ".join(types)
            required = "yes" if required_here or key in node.get("required", []) else "—"
            desc = child.get("description", "").replace("|", "\\|").replace("\n", " ")
            rows.append(("`" + ".".join(path) + "`", str(types), default, required, desc))
            walk(child, path)
        additional = node.get("additionalProperties")
        if prefix and isinstance(additional, dict) and additional.get("type") == "object":
            dynamic_path = prefix + ("<name>",)
            rows.append(("`" + ".".join(dynamic_path) + "`", "object", "—", "—",
                         additional.get("description", "")))
            walk(additional, dynamic_path)
        if prefix and node.get("type") == "array" and isinstance(node.get("items"), dict):
            # Array item schemas use [] path notation; required applies to the item object.
            walk(node["items"], prefix + ("[]",))
    walk(schema)
    lines = ["# Values schema reference", "", "Generated from [`values.schema.json`](../values.schema.json) and [`values.yaml`](../values.yaml) by `tools/generate-values-reference.py`. Do not edit this table by hand; `--check` verifies it is current.", "", "This is a mechanical inventory, not the authoritative usage guide. See [`values.md`](values.md) for merge semantics, examples, render-time behavior, and guidance. In particular, maps deep-merge and lists replace during Helm coalescing; this table does not describe every runtime constraint. Dynamic named-map entries use `<name>` and app defaults are not listed because app names vary.", "", "| Path | Type | Default | Required | Description |", "|---|---|---|---|---|"]
    lines.extend("| " + " | ".join(row) + " |" for row in rows)
    lines += ["", "## Open-ended passthrough", "", "`apps.<name>` intentionally accepts additional keys beyond its documented properties; app-level and operator-native structures pass through for Kubernetes/operator-specific configuration. The chart types established interfaces for editor support, while render-time template validation may impose additional constraints. Other schema nodes marked `additionalProperties` likewise admit the documented open-ended resources. This flexibility is intentional, not an omission in this table.", ""]
    return "\n".join(lines), len(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="fail if the generated reference is stale")
    args = parser.parse_args()
    try:
        schema = json.loads((ROOT / "values.schema.json").read_text(encoding="utf-8"))
        defaults = parse_defaults(ROOT / "values.yaml")
        content, count = generate(schema, defaults)
        output = ROOT / "docs/values-schema-reference.md"
        if args.check:
            if not output.exists() or output.read_text(encoding="utf-8") != content:
                print("stale: run python3 tools/generate-values-reference.py", file=sys.stderr)
                return 1
            print(f"current: {count} schema paths")
        else:
            output.write_text(content, encoding="utf-8")
            print(f"generated {output.relative_to(ROOT)}: {count} schema paths")
        return 0
    except (OSError, ValueError, TypeError) as exc:
        print(f"generation failed: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
