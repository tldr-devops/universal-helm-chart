#!/usr/bin/env python3
"""Cross-resource semantic checks for rendered Kubernetes manifests."""
import argparse
import sys

import yaml

WORKLOADS = {"Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob"}


class SemanticError(Exception):
    pass


def pod_spec(obj):
    kind = obj.get("kind")
    spec = obj.get("spec") or {}
    if kind == "CronJob":
        return ((spec.get("jobTemplate") or {}).get("spec") or {}).get("template") or {}
    if kind in WORKLOADS:
        return spec.get("template") or {}
    return {}


def resource_name(obj):
    return ((obj.get("metadata") or {}).get("name"))


POD_ONLY_SECURITY_FIELDS = {"fsGroup", "fsGroupChangePolicy", "supplementalGroups", "sysctls"}
CONTAINER_ONLY_SECURITY_FIELDS = {"allowPrivilegeEscalation", "readOnlyRootFilesystem", "capabilities", "privileged", "procMount"}


def selector_values(podspec):
    """Yield selector values used for scheduling without exposing their content."""
    constraints = podspec.get("topologySpreadConstraints") or []
    for constraint in constraints:
        selector = constraint.get("labelSelector") or {}
        yield from selector.get("matchLabels", {}).values()
        for expression in selector.get("matchExpressions") or []:
            yield from expression.get("values") or []

    affinity = podspec.get("affinity") or {}
    for group in (affinity.get("podAffinity") or {}, affinity.get("podAntiAffinity") or {}):
        terms = list(group.get("requiredDuringSchedulingIgnoredDuringExecution") or [])
        terms += [entry.get("podAffinityTerm") or {} for entry in group.get("preferredDuringSchedulingIgnoredDuringExecution") or []]
        for term in terms:
            selector = term.get("labelSelector") or {}
            yield from selector.get("matchLabels", {}).values()
            for expression in selector.get("matchExpressions") or []:
                yield from expression.get("values") or []


def has_unexpanded_template(value):
    return isinstance(value, str) and ("{{" in value or "}}" in value)


def check_documents(documents, example):
    docs = [d for d in documents if isinstance(d, dict)]
    workloads = [d for d in docs if d.get("kind") in WORKLOADS and resource_name(d)]
    services = {resource_name(d): d for d in docs if d.get("kind") == "Service" and resource_name(d)}
    errors = []

    # This checks rendered fixture surfaces only. Arbitrary extraObjects supplied by a
    # consumer are caller-provided content and are outside this fixture check.
    for doc in docs:
        if doc.get("kind") == "Secret":
            # Keep diagnostics limited to kind/name; never include Secret data.
            errors.append(f"{example}: {resource_name(doc) or '<unnamed>'} Secret: raw core Secret resources are not allowed in rendered fixtures")

    def fail(obj, path, message):
        # Never include rendered field values: manifests can contain sensitive data.
        errors.append(f"{example}: {resource_name(obj) or '<unnamed>'} {obj.get('kind', '<unknown>')} {path}: {message}")

    # Automatic service convention: same resource name as workload.
    for service_name, service in services.items():
        matches = [w for w in workloads if resource_name(w) == service_name]
        for workload in matches:
            labels = ((pod_spec(workload).get("metadata") or {}).get("labels") or {})
            selector = (service.get("spec") or {}).get("selector") or {}
            if not selector or any(labels.get(k) != v for k, v in selector.items()):
                fail(service, "spec.selector", "does not match workload Pod labels")

    for hpa in (d for d in docs if d.get("kind") == "HorizontalPodAutoscaler"):
        spec = hpa.get("spec") or {}
        target = spec.get("scaleTargetRef") or {}
        target_name = target.get("name")
        target_kind = target.get("kind")
        candidates = [w for w in workloads if resource_name(w) == target_name and w.get("kind") == target_kind]
        if not candidates:
            fail(hpa, "spec.scaleTargetRef", "does not resolve to a rendered workload")
            continue
        metrics = spec.get("metrics") or []
        cpu_util = any(m.get("type") == "Resource" and
                       (m.get("resource") or {}).get("name") == "cpu" and
                       (m.get("resource") or {}).get("target", {}).get("type") == "Utilization"
                       for m in metrics)
        if cpu_util:
            for workload in candidates:
                containers = (pod_spec(workload).get("spec") or {}).get("containers") or []
                for i, container in enumerate(containers):
                    requests = (container.get("resources") or {}).get("requests") or {}
                    if "cpu" not in requests:
                        fail(hpa, f"spec.metrics.cpu.target (target container[{i}])", "CPU Utilization requires CPU requests on every target container")

    for workload in workloads:
        pod = pod_spec(workload)
        podspec = pod.get("spec") or {}
        pod_security = podspec.get("securityContext") or {}
        for field in sorted(CONTAINER_ONLY_SECURITY_FIELDS & pod_security.keys()):
            fail(workload, f"spec.template.spec.securityContext.{field}", "is container-only and cannot be set at Pod level")
        for value in selector_values(podspec):
            if has_unexpanded_template(value):
                fail(workload, "spec.template.spec scheduling selector", "contains an unexpanded template expression")
        declared = {v.get("name") for v in podspec.get("volumes") or [] if isinstance(v, dict)}
        if workload.get("kind") == "StatefulSet":
            declared.update(v.get("metadata", {}).get("name") for v in (workload.get("spec") or {}).get("volumeClaimTemplates") or [] if isinstance(v, dict))
        containers = list(podspec.get("containers") or []) + list(podspec.get("initContainers") or []) + list(podspec.get("ephemeralContainers") or [])
        for ci, container in enumerate(containers):
            container_security = container.get("securityContext") or {}
            for field in sorted(POD_ONLY_SECURITY_FIELDS & container_security.keys()):
                fail(workload, f"spec.template.spec.containers[{ci}].securityContext.{field}", "is Pod-only and cannot be set on a container")
            for mi, mount in enumerate(container.get("volumeMounts") or []):
                if mount.get("name") not in declared:
                    fail(workload, f"spec.template.spec.containers[{ci}].volumeMounts[{mi}].name", "has no matching PodSpec volume or claim template")

    # For route backends, only validate when a same-fixture Service name is present.
    for route in (d for d in docs if d.get("kind") in {"HTTPRoute", "GRPCRoute", "TCPRoute", "TLSRoute", "UDPRoute"}):
        rules = (route.get("spec") or {}).get("rules") or []
        for ri, rule in enumerate(rules):
            refs = rule.get("backendRefs") or []
            for bi, ref in enumerate(refs):
                name = ref.get("name")
                service = services.get(name)
                if service is None:
                    continue
                port = ref.get("port")
                ports = (service.get("spec") or {}).get("ports") or []
                if not any(p.get("port") == port for p in ports):
                    fail(route, f"spec.rules[{ri}].backendRefs[{bi}].port", "does not resolve to a rendered Service port")

    return errors


def self_test():
    def obj(kind, name, spec):
        return {"apiVersion": "v1", "kind": kind, "metadata": {"name": name}, "spec": spec}
    pod = lambda labels, containers=None, volumes=None: {"metadata": {"labels": labels}, "spec": {"containers": containers or [{"name": "app", "image": "x"}], "volumes": volumes or []}}
    dep = obj("Deployment", "app", {"template": pod({"app": "wrong"})})
    svc = obj("Service", "app", {"selector": {"app": "right"}, "ports": [{"port": 80}]})
    svc["metadata"]["annotations"] = {"uchart.dev/automatic-service": "true"}
    hpa = obj("HorizontalPodAutoscaler", "scale", {"scaleTargetRef": {"apiVersion": "apps/v1", "kind": "Deployment", "name": "absent"}})
    hpa_cpu = obj("HorizontalPodAutoscaler", "cpu-scale", {"scaleTargetRef": {"kind": "Deployment", "name": "app"}, "metrics": [{"type": "Resource", "resource": {"name": "cpu", "target": {"type": "Utilization", "averageUtilization": 80}}}]})
    mount_dep = obj("Deployment", "mounted", {"template": pod({}, [{"name": "app", "image": "x", "volumeMounts": [{"name": "missing", "mountPath": "/x"}]}])})
    route = obj("HTTPRoute", "route", {"rules": [{"backendRefs": [{"name": "app", "port": 81}]}]})
    cases = [
        ("service selector", [dep, svc], "spec.selector"),
        ("missing HPA target", [hpa], "scaleTargetRef"),
        ("missing CPU request", [dep, hpa_cpu], "CPU requests"),
        ("missing volume", [mount_dep], "volumeMounts"),
        ("invalid service port", [svc, route], "Service port"),
    ]
    for label, docs, expected in cases:
        errors = check_documents(docs, "self-test")
        if not any(expected in e for e in errors):
            raise SystemExit(f"semantic self-test failed: {label}")
    # Kubernetes security fields are scoped to either Pod or container securityContext.
    for field in sorted(CONTAINER_ONLY_SECURITY_FIELDS):
        invalid = obj("Deployment", "bad-pod-security", {"template": pod({}, [{"name": "app", "image": "x"}])})
        invalid["spec"]["template"]["spec"]["securityContext"] = {field: {}}
        if not any("container-only" in e for e in check_documents([invalid], "self-test")):
            raise SystemExit(f"semantic self-test failed: Pod securityContext accepted {field}")
    for field in sorted(POD_ONLY_SECURITY_FIELDS):
        invalid = obj("Deployment", "bad-container-security", {"template": pod({}, [{"name": "app", "image": "x", "securityContext": {field: {}}}])})
        if not any("Pod-only" in e for e in check_documents([invalid], "self-test")):
            raise SystemExit(f"semantic self-test failed: container securityContext accepted {field}")
    selector_cases = []
    selector_cases.append({"topologySpreadConstraints": [{"labelSelector": {"matchLabels": {"app": "{{ .Release.Name }}"}}}]})
    expression = {"key": "app", "operator": "In", "values": ["x}}"]}
    selector_cases.append({"affinity": {"podAffinity": {"requiredDuringSchedulingIgnoredDuringExecution": [{"labelSelector": {"matchExpressions": [expression]}}]}}})
    term = {"labelSelector": {"matchLabels": {"app": "{{bad"}}}
    selector_cases.append({"affinity": {"podAntiAffinity": {"preferredDuringSchedulingIgnoredDuringExecution": [{"weight": 1, "podAffinityTerm": term}]}}})
    for selector in selector_cases:
        invalid = obj("Deployment", "bad-selector", {"template": pod({}, [{"name": "app", "image": "x"}])})
        invalid["spec"]["template"]["spec"].update(selector)
        if not any("unexpanded template expression" in e for e in check_documents([invalid], "self-test")):
            raise SystemExit("semantic self-test failed: unexpanded scheduling selector accepted")
    # Unmatched literal/external route target must remain permitted.
    external = obj("HTTPRoute", "external", {"rules": [{"backendRefs": [{"name": "outside", "port": 9999}]}]})
    if check_documents([external], "self-test"):
        raise SystemExit("semantic self-test failed: external backend rejected")
    # Existing service, valid port; valid matching service and workload; valid volume.
    good_pod = pod({"app": "right"}, [{"name": "app", "image": "x", "resources": {"requests": {"cpu": "100m"}}, "volumeMounts": [{"name": "data", "mountPath": "/data"}]}], [{"name": "data", "emptyDir": {}}])
    good_dep = obj("Deployment", "app", {"template": good_pod})
    good_pod["spec"]["securityContext"] = {"fsGroup": 1000}
    good_pod["spec"]["containers"][0]["securityContext"] = {"readOnlyRootFilesystem": True}
    good_pod["spec"]["topologySpreadConstraints"] = [{"labelSelector": {"matchLabels": {"app.kubernetes.io/name": "app"}, "matchExpressions": [{"key": "app.kubernetes.io/instance", "operator": "In", "values": ["release"]}]}}]
    good_pod["spec"]["affinity"] = {"podAffinity": {"requiredDuringSchedulingIgnoredDuringExecution": [{"labelSelector": {"matchLabels": {"app.kubernetes.io/name": "app"}}}]}}
    good_hpa = obj("HorizontalPodAutoscaler", "ok", {"scaleTargetRef": {"kind": "Deployment", "name": "app"}, "metrics": [{"type": "Resource", "resource": {"name": "cpu", "target": {"type": "Utilization"}}}]})
    good_route = obj("HTTPRoute", "ok-route", {"rules": [{"backendRefs": [{"name": "app", "port": 80}]}]})
    if check_documents([good_dep, svc, good_hpa, good_route], "self-test"):
        raise SystemExit("semantic self-test failed: valid fixture rejected")
    raw_secret = obj("Secret", "synthetic-secret", {"data": {"password": "synthetic-sensitive-value"}})
    secret_errors = check_documents([raw_secret], "self-test")
    if len(secret_errors) != 1 or "synthetic-secret" not in secret_errors[0] or "synthetic-sensitive-value" in secret_errors[0]:
        raise SystemExit("semantic self-test failed: raw Secret not safely rejected")
    allowed_secret_kinds = [obj(kind, f"allowed-{kind.lower()}", {}) for kind in ("SecretStore", "ExternalSecret", "SealedSecret")]
    if check_documents(allowed_secret_kinds, "self-test"):
        raise SystemExit("semantic self-test failed: external secret resource kind rejected")
    print("[semantic-checks] self-test passed (security scope and scheduling selector cases; raw Secret rejected safely; valid and external cases accepted)")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rendered")
    parser.add_argument("--example", default="<unknown>")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if not args.rendered:
        parser.error("--rendered is required unless --self-test is used")
    try:
        with open(args.rendered, encoding="utf-8") as stream:
            docs = list(yaml.safe_load_all(stream))
    except (OSError, yaml.YAMLError):
        print(f"{args.example}: rendered manifest could not be parsed", file=sys.stderr)
        return 1
    errors = check_documents(docs, args.example)
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
