#!/usr/bin/env python3
"""Structural assertion harness for the universal-app chart.

Parses a rendered manifest (multi-document YAML) and evaluates expectations
from an example's checks.yaml:

  expect:                       # documents that MUST exist
    - kind: Deployment
      name: demo-api            # exact metadata.name
      labels:                   # subset match on metadata.labels
        app.kubernetes.io/component: api
      fields:                   # dotted-path subset match on the document
        spec.replicas: 3
        spec.template.spec.containers.0.image: ghcr.io/example/api:1.0
  absent:                       # documents that MUST NOT exist
    - kind: HorizontalPodAutoscaler
      name: demo-api
  count:
    Service: 2                  # exact document count per kind
  security:                     # built-in security sanity checks (optional, default on)
    defaultContainerSecurityContext: true

Exit code 0 = all checks pass; nonzero with a report otherwise.
"""

import argparse
import fnmatch
import sys

import yaml


def load_docs(path):
    with open(path, "r", encoding="utf-8") as fh:
        return [d for d in yaml.safe_load_all(fh.read()) if isinstance(d, dict)]


def get_path(doc, dotted):
    """Walk a dotted path, tolerating dict keys that themselves contain dots
    (e.g. label keys like app.kubernetes.io/name) via greedy longest-match."""
    cur = doc
    rest = dotted.split(".")
    while rest:
        if isinstance(cur, list):
            try:
                cur = cur[int(rest[0])]
                rest = rest[1:]
                continue
            except (ValueError, IndexError):
                return None
        if not isinstance(cur, dict):
            return None
        matched = False
        for take in range(len(rest), 0, -1):
            key = ".".join(rest[:take])
            if key in cur:
                cur = cur[key]
                rest = rest[take:]
                matched = True
                break
        if not matched:
            return None
    return cur


def find_doc(docs, kind=None, name=None, name_glob=None, labels=None):
    out = []
    for d in docs:
        if kind and d.get("kind") != kind:
            continue
        md = d.get("metadata", {}) or {}
        if name and md.get("name") != name:
            continue
        if name_glob and not fnmatch.fnmatch(md.get("name", ""), name_glob):
            continue
        if labels:
            dl = md.get("labels", {}) or {}
            if any(dl.get(k) != v for k, v in labels.items()):
                continue
        out.append(d)
    return out


def check_fields(doc, fields, errs, where):
    for path, expected in (fields or {}).items():
        if path.endswith(".@len"):
            actual = get_path(doc, path[: -len(".@len")])
            want = int(str(expected).lstrip("@"))
            if not isinstance(actual, (list, dict, str)) or len(actual) != want:
                errs.append(f"{where}: field {path} = "
                            f"{len(actual) if hasattr(actual, '__len__') else None}, want len {want}")
            continue
        base, op = path, ""
        for suffix, name in ((".@startsWith", "startsWith"), (".@endsWith", "endsWith")):
            if path.endswith(suffix):
                base, op = path[: -len(suffix)], name
                break
        actual = get_path(doc, base)
        if op == "startsWith":
            if not (isinstance(actual, str) and actual.startswith(str(expected))):
                errs.append(f"{where}: field {base} = {actual!r}, want starts with {expected!r}")
            continue
        if isinstance(expected, dict) and isinstance(actual, dict):
            for k, v in expected.items():
                if actual.get(k) != v:
                    errs.append(f"{where}: field {path}.{k} = {actual.get(k)!r}, want {v!r}")
        elif actual != expected:
            errs.append(f"{where}: field {path} = {actual!r}, want {expected!r}")


def check_security(docs, opts, errs):
    if not opts.get("defaultContainerSecurityContext", True):
        return
    for d in docs:
        kind = d.get("kind")
        if kind not in ("Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob", "Pod"):
            continue
        if kind == "CronJob":
            specs = [d.get("spec", {}).get("jobTemplate", {}).get("spec", {}).get("template", {}).get("spec", {})]
        elif kind == "Pod":
            specs = [d.get("spec", {})]
        else:
            specs = [d.get("spec", {}).get("template", {}).get("spec", {})]
        for spec in specs:
            for c in spec.get("containers", []):
                sc = c.get("securityContext")
                if sc is None:
                    errs.append(
                        f"security: {kind}/{(d.get('metadata') or {}).get('name')} container "
                        f"{c.get('name')}: missing securityContext"
                    )
                elif sc.get("allowPrivilegeEscalation") is not False:
                    errs.append(
                        f"security: {kind}/{(d.get('metadata') or {}).get('name')} container "
                        f"{c.get('name')}: allowPrivilegeEscalation is not false"
                    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rendered", required=True)
    ap.add_argument("--checks", required=True)
    ap.add_argument("--example", default="example")
    args = ap.parse_args()

    docs = load_docs(args.rendered)
    with open(args.checks, "r", encoding="utf-8") as fh:
        spec = yaml.safe_load(fh.read()) or {}

    errs, passed = [], []

    for exp in spec.get("expect", []) or []:
        hits = find_doc(docs, exp.get("kind"), exp.get("name"), exp.get("nameGlob"), exp.get("labels"))
        if len(hits) < (exp.get("atLeast", 1)):
            errs.append(f"expect: {exp.get('kind')} name={exp.get('name') or exp.get('nameGlob')} "
                        f"not found (hits={len(hits)})")
            continue
        if exp.get("count") is not None and len(hits) != exp["count"]:
            errs.append(f"expect: {exp.get('kind')} name={exp.get('name')}: found {len(hits)}, want {exp['count']}")
        if exp.get("exactlyOne"):
            if len(hits) != 1:
                errs.append(f"expect: {exp.get('kind')} name={exp.get('name')}: found {len(hits)}, want exactly 1")
                continue
        for h in hits[:1] if exp.get("firstOnly") else hits:
            where = f"{h.get('kind')}/{(h.get('metadata') or {}).get('name')}"
            check_fields(h, exp.get("fields"), errs, where)
        passed.append(f"expect {exp.get('kind')}/{exp.get('name') or exp.get('nameGlob')}")

    for miss in spec.get("absent", []) or []:
        hits = find_doc(docs, miss.get("kind"), miss.get("name"), miss.get("nameGlob"), miss.get("labels"))
        if hits:
            names = ",".join((h.get("metadata") or {}).get("name", "?") for h in hits)
            errs.append(f"absent: {miss.get('kind')} matching '{names}' unexpectedly present")
        else:
            passed.append(f"absent {miss.get('kind')}/{miss.get('name') or miss.get('nameGlob')}")

    for kind, want in (spec.get("count") or {}).items():
        got = len(find_doc(docs, kind))
        if got != int(want):
            errs.append(f"count: {kind} = {got}, want {want}")
        else:
            passed.append(f"count {kind}={want}")

    sec = spec.get("security", {})
    if sec is True:
        sec = {"defaultContainerSecurityContext": True}
    if isinstance(sec, dict):
        check_security(docs, sec, errs)

    print(f"[checks:{args.example}] docs={len(docs)} passed={len(passed)} failed={len(errs)}")
    for e in errs:
        print(f"  FAIL {e}")
    sys.exit(1 if errs else 0)


if __name__ == "__main__":
    main()
