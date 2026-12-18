#!/usr/bin/env python3
"""Read-only Kubernetes API availability check for rendered chart inventory."""
import argparse
import json
import pathlib
import re
import subprocess
import sys
import urllib.parse


def run(kubectl, context, *args):
    try:
        return subprocess.run([kubectl, "--context", context, *args], text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    except OSError:
        return None


SEMVER = re.compile(r"v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?\Z")


def version_tuple(text):
    match = SEMVER.fullmatch(text)
    if not match:
        return None
    pre = match.group(4)
    identifiers = pre.split(".") if pre else []
    if any(not x or (x.isdigit() and len(x) > 1 and x[0] == "0") for x in identifiers):
        return None
    return tuple(map(int, match.group(1, 2, 3))), identifiers


def compare_version(a, b):
    if a[0] != b[0]:
        return (a[0] > b[0]) - (a[0] < b[0])
    ap, bp = a[1], b[1]
    if not ap or not bp:
        return (not ap) - (not bp)
    for x, y in zip(ap, bp):
        if x == y:
            continue
        xn, yn = x.isdigit(), y.isdigit()
        if xn and yn:
            return (int(x) > int(y)) - (int(x) < int(y))
        if xn != yn:
            return -1 if xn else 1
        return (x > y) - (x < y)
    return (len(ap) > len(bp)) - (len(ap) < len(bp))


def supports_constraint(constraint, version):
    # Helm/Masterminds comparator-set semantics: supported operators are deliberately
    # limited to comma/space ANDed full versions. Reject all other syntax explicitly.
    parts = constraint.split()
    if not parts:
        return None
    for part in parts:
        m = re.fullmatch(r"(>=|<=|>|<|=)?(v?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?)", part)
        if not m:
            return None
        target = version_tuple(m.group(2))
        if target is None:
            return None
        cmp = compare_version(version, target)
        op = m.group(1) or "="
        if not {">=": cmp >= 0, "<=": cmp <= 0, ">": cmp > 0, "<": cmp < 0, "=": cmp == 0}[op]:
            return False
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__ + " Checks API availability only—not operator health, named objects, or runtime.")
    parser.add_argument("--context", required=True, help="explicit kubectl context; never defaults to current-context")
    parser.add_argument("--inventory", required=True, help="JSON inventory of {group,version,kind} records from rendered Helm output")
    parser.add_argument("--chart", default=".", help="chart directory (default: current directory)")
    parser.add_argument("--kubectl", default="kubectl")
    args = parser.parse_args()
    chart = pathlib.Path(args.chart)
    try:
        chart_yaml = (chart / "Chart.yaml").read_text()
        floor = re.search(r"(?m)^kubeVersion:\s*[\"']?([^\"'\s]+)", chart_yaml).group(1)
        floor = floor.strip()
        inventory = json.loads(pathlib.Path(args.inventory).read_text())
        if not isinstance(inventory, list) or any(not isinstance(x, dict) or not all(isinstance(x.get(k), str) for k in ("group", "version", "kind")) for x in inventory):
            raise ValueError("inventory must be a JSON array of group/version/kind objects")
    except (OSError, ValueError, AttributeError, TypeError) as exc:
        print(f"FAIL: invalid local input ({type(exc).__name__})", file=sys.stderr); return 2

    result = run(args.kubectl, args.context, "version", "-o", "json")
    if result is None:
        print("UNREACHABLE: kubectl unavailable"); return 2
    if result.returncode:
        err = result.stderr.lower()
        state = "FORBIDDEN" if "forbidden" in err or "unauthorized" in err else "UNREACHABLE"
        print(f"{state}: target version query failed (details suppressed)"); return 2
    try:
        server = json.loads(result.stdout)["serverVersion"]["gitVersion"].lstrip("v")
        actual = version_tuple(server)
    except (ValueError, KeyError, TypeError):
        actual = None
    if actual is None:
        print("UNREACHABLE: target returned an unrecognized Kubernetes version"); return 2
    compatible = supports_constraint(floor, actual)
    if compatible is None:
        print("FAIL: unsupported chart kubeVersion constraint", file=sys.stderr); return 2
    if not compatible:
        print(f"INCOMPATIBLE: target Kubernetes {server} does not satisfy chart kubeVersion constraint {floor}"); return 1

    versions_to_query = set()
    for endpoint in ("/api", "/apis"):
        result = run(args.kubectl, args.context, "get", "--raw", endpoint)
        if result is None or result.returncode:
            err = (result.stderr.lower() if result else "")
            state = "FORBIDDEN" if "forbidden" in err or "unauthorized" in err else "UNREACHABLE"
            print(f"{state}: target API discovery failed (details suppressed)"); return 2
        try:
            data = json.loads(result.stdout)
            if not isinstance(data, dict):
                raise ValueError("discovery root must be object")
            if endpoint == "/api":
                versions = data.get("versions")
                if not isinstance(versions, list) or any(not isinstance(v, str) for v in versions):
                    raise ValueError("invalid core versions")
                for version in versions:
                    if not re.fullmatch(r"[A-Za-z0-9.-]+", version):
                        raise ValueError("invalid core version")
                    versions_to_query.add(("", version))
            else:
                groups = data.get("groups")
                if not isinstance(groups, list):
                    raise ValueError("invalid groups")
                versions = []
                for group in groups:
                    if not isinstance(group, dict) or not isinstance(group.get("versions"), list):
                        raise ValueError("invalid group")
                    for v in group["versions"]:
                        if not isinstance(v, dict) or not isinstance(v.get("groupVersion"), str):
                            raise ValueError("invalid group version")
                        group_version = v["groupVersion"]
                        parts = group_version.split("/")
                        if len(parts) != 2 or not all(re.fullmatch(r"[A-Za-z0-9.-]+", p) for p in parts):
                            raise ValueError("invalid group version")
                        if v.get("group", group.get("name")) != group.get("name"):
                            raise ValueError("inconsistent group")
                        versions_to_query.add(tuple(parts))
        except (ValueError, KeyError, TypeError):
            print("UNREACHABLE: invalid target discovery response"); return 2
    served = set()
    for group, version in sorted(versions_to_query):
        path = "/api/" + urllib.parse.quote(version, safe="") if not group else "/apis/" + urllib.parse.quote(group, safe="") + "/" + urllib.parse.quote(version, safe="")
        result = run(args.kubectl, args.context, "get", "--raw", path)
        if result is None or result.returncode:
            err = result.stderr.lower() if result else ""
            state = "FORBIDDEN" if "forbidden" in err or "unauthorized" in err else "UNREACHABLE"
            print(f"{state}: target API discovery failed (details suppressed)"); return 2
        try:
            data = json.loads(result.stdout)
            resources = data["resources"]
            if not isinstance(resources, list):
                raise ValueError("invalid resources")
            for resource in resources:
                if not isinstance(resource, dict) or not isinstance(resource.get("kind"), str):
                    raise ValueError("invalid resource")
                served.add((group, version, resource["kind"]))
        except (ValueError, KeyError, TypeError):
            print("UNREACHABLE: invalid target discovery response"); return 2
    required = {(x["group"], x["version"], x["kind"]) for x in inventory}
    missing = sorted(required - served)
    if missing:
        labels = [((g + "/") if g else "") + v + ", kind=" + k for g, v, k in missing]
        print("MISSING API: " + ", ".join(labels)); return 1
    print(f"PASS: Kubernetes {server}; all {len(inventory)} inventoried GVKs are served. API availability only—not operator health, named objects, or runtime.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
