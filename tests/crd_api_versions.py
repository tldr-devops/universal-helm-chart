#!/usr/bin/env python3
"""Offline regression for chart-generated CRD API-version overrides."""
from pathlib import Path
import subprocess
import sys
import tempfile

import yaml

ROOT = Path(__file__).resolve().parents[1]
# Existing fixture inputs supply the minimum valid configuration for each kind.
CASES = {
    "examples/gateway-api/values.yaml": {
        "gateway.networking.k8s.io": {k: "regression" for k in ("HTTPRoute", "GRPCRoute", "TCPRoute", "UDPRoute", "TLSRoute")},
    },
    "examples/external-secrets/values.yaml": {
        "external-secrets.io": {k: "regression" for k in ("ExternalSecret", "SecretStore", "ClusterSecretStore")},
        "cert-manager.io": {k: "regression" for k in ("Certificate", "Issuer", "ClusterIssuer")},
    },
    "examples/sealed-secrets/values.yaml": {"bitnami.com": {"SealedSecret": "regression"}},
    "examples/integrations/values.yaml": {
        "cilium.io": {"CiliumNetworkPolicy": "regression", "CiliumClusterwideNetworkPolicy": "regression"},
        "argoproj.io": {"Application": "regression", "ApplicationSet": "regression"},
    },
    "examples/autoscaling/values.yaml": {"keda.sh": {"ScaledObject": "regression"}},
    "examples/monitoring/values.yaml": {"monitoring.coreos.com": {k: "regression" for k in ("ServiceMonitor", "PodMonitor", "PrometheusRule")}},
}
EXPECTED = {kind: group + "/regression" for overrides in CASES.values() for group, kinds in overrides.items() for kind in kinds}
DEFAULTS = {
    **{k: "gateway.networking.k8s.io/v1" for k in ("HTTPRoute", "GRPCRoute", "TCPRoute", "UDPRoute", "TLSRoute")},
    **{k: "external-secrets.io/v1" for k in ("ExternalSecret", "SecretStore", "ClusterSecretStore")},
    "SealedSecret": "bitnami.com/v1alpha1",
    **{k: "cert-manager.io/v1" for k in ("Certificate", "Issuer", "ClusterIssuer")},
    **{k: "cilium.io/v2" for k in ("CiliumNetworkPolicy", "CiliumClusterwideNetworkPolicy")},
    "ScaledObject": "keda.sh/v1alpha1",
    **{k: "monitoring.coreos.com/v1" for k in ("ServiceMonitor", "PodMonitor", "PrometheusRule")},
    **{k: "argoproj.io/v1alpha1" for k in ("Application", "ApplicationSet")},
}


def render(values_path: str, overrides: dict) -> list[dict]:
    with tempfile.NamedTemporaryFile(mode="w", suffix=".yaml", encoding="utf-8") as overlay:
        yaml.safe_dump({"global": {"allowClusterScopedResources": True, "externalSecrets": {"apiVersion": ""}, "crdApiVersions": overrides}, "clusterSecretStores": {"synthetic": {"spec": {}}}, "clusterIssuers": {"synthetic": {"spec": {}}}}, overlay)
        overlay.flush()
        proc = subprocess.run(["helm", "template", "demo", str(ROOT), "-f", str(ROOT / values_path), "-f", overlay.name], text=True, capture_output=True)
    if proc.returncode:
        raise AssertionError(f"helm template failed for {values_path}: {proc.stderr}")
    return [doc for doc in yaml.safe_load_all(proc.stdout) if isinstance(doc, dict)]


def main() -> None:
    seen = {}
    for fixture, overrides in CASES.items():
        docs = render(fixture, overrides)
        for doc in docs:
            if doc.get("kind") in EXPECTED:
                seen.setdefault(doc["kind"], []).append(doc.get("apiVersion"))
    missing = set(EXPECTED) - set(seen)
    expected = {kind: f"{DEFAULTS[kind].split('/', 1)[0]}/regression" for kind in DEFAULTS}
    wrong = {k: (seen[k], v) for k, v in expected.items() if k in seen and v not in seen[k]}
    if missing or wrong:
        raise SystemExit(f"CRD API override mismatch: missing={sorted(missing)} wrong={wrong}")
    if len(DEFAULTS) != 20:
        raise SystemExit(f"test definition drift: expected 20 kinds, got {len(DEFAULTS)}")

    # Legacy ESO override retains precedence over the shared registry setting.
    legacy = {"external-secrets.io": {"ExternalSecret": "registry-version"}}
    with tempfile.NamedTemporaryFile(mode="w", suffix=".yaml", encoding="utf-8") as overlay:
        yaml.safe_dump({"global": {"externalSecrets": {"apiVersion": "external-secrets.io/v7"}, "crdApiVersions": legacy}}, overlay)
        overlay.flush()
        proc = subprocess.run(["helm", "template", "demo", str(ROOT), "-f", str(ROOT / "examples/external-secrets/values.yaml"), "-f", overlay.name], text=True, capture_output=True)
    if proc.returncode:
        raise AssertionError(f"legacy ESO override render failed: {proc.stderr}")
    docs = [doc for doc in yaml.safe_load_all(proc.stdout) if isinstance(doc, dict)]
    ext = next(d for d in docs if d.get("kind") == "ExternalSecret")
    if ext.get("apiVersion") != "external-secrets.io/v7":
        raise SystemExit(f"legacy externalSecrets.apiVersion precedence changed: {ext.get('apiVersion')!r}")

    # Invalid registry kinds/versions must be rejected during Helm rendering.
    with tempfile.NamedTemporaryFile(mode="w", suffix=".yaml", encoding="utf-8") as overlay:
        yaml.safe_dump({"global": {"crdApiVersions": {"external-secrets.io": {"NoSuchKind": "v9"}}}}, overlay)
        overlay.flush()
        proc = subprocess.run(["helm", "template", "demo", str(ROOT), "-f", str(ROOT / "examples/minimal/values.yaml"), "-f", overlay.name], text=True, capture_output=True)
    if proc.returncode == 0:
        raise SystemExit("unknown CRD API-version kind unexpectedly rendered")
    print("[crd-api-versions] 20 kinds, legacy precedence, invalid kind: PASS")


if __name__ == "__main__":
    main()
