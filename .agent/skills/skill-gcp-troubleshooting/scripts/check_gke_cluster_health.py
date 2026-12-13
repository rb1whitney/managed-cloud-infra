#!/usr/bin/env python3
"""Read-only GKE Autopilot, Cloud Service Mesh, ArgoCD, and ESO health check."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys


def _run(cmd: list[str], env: dict[str, str] | None = None) -> tuple[int, str, str]:
    proc = subprocess.run(cmd, capture_output=True, text=True, env=env, check=False)
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def check_cluster_health(project_id: str, namespace: str, kubeconfig: str | None) -> int:
    """Run read-only health checks and return 0 if healthy, 1 otherwise."""
    env = os.environ.copy()
    if kubeconfig:
        env["KUBECONFIG"] = kubeconfig

    failures = 0

    def report(ok: bool, label: str, detail: str) -> None:
        nonlocal failures
        tag = "PASS" if ok else "FAIL"
        print(f"[{tag}] {label}: {detail}")
        if not ok:
            failures += 1

    # 1. Fleet Cloud Service Mesh state
    rc, out, err = _run(
        ["gcloud", "container", "fleet", "mesh", "describe", "--project", project_id, "--format=json"],
        env=env,
    )
    if rc != 0:
        report(False, "fleet/servicemesh", err or "gcloud describe failed")
    else:
        data = json.loads(out)
        states = data.get("membershipStates", {})
        cp_state = "UNKNOWN"
        dp_state = "UNKNOWN"
        for member in states.values():
            sm = member.get("servicemesh", {})
            cp_state = sm.get("controlPlaneManagement", {}).get("state", "UNKNOWN")
            dp_state = sm.get("dataPlaneManagement", {}).get("state", "UNKNOWN")
        report(
            cp_state == "ACTIVE" and dp_state == "ACTIVE",
            "fleet/servicemesh",
            f"controlPlane={cp_state}, dataPlane={dp_state}",
        )

    # 2. Nodes Ready
    rc, out, err = _run(["kubectl", "get", "nodes", "-o", "json"], env=env)
    if rc != 0:
        report(False, "k8s/nodes", err)
    else:
        nodes = json.loads(out).get("items", [])
        ready = sum(
            1
            for n in nodes
            if any(c.get("type") == "Ready" and c.get("status") == "True" for c in n.get("status", {}).get("conditions", []))
        )
        report(ready >= 1 and ready == len(nodes), "k8s/nodes", f"{ready}/{len(nodes)} Ready")

    # 3. ASM Mutating Webhook & Stale Self-Hosted Validator Check
    rc, out, err = _run(["kubectl", "get", "mutatingwebhookconfiguration", "istiod-asm-managed", "-o", "json"], env=env)
    report(rc == 0, "mesh/webhook/istiod-asm-managed", "present" if rc == 0 else (err or "missing"))

    rc_val, out_val, _ = _run(["kubectl", "get", "validatingwebhookconfigurations", "-o", "json"], env=env)
    if rc_val == 0:
        names = [w.get("metadata", {}).get("name", "") for w in json.loads(out_val).get("items", [])]
        stale = [n for n in names if n in ("istio-validator-istio-system", "istiod-default-validator")]
        report(not stale, "mesh/stale-validators", "none" if not stale else f"stale={stale}")

    # 4. ArgoCD Applications
    rc, out, err = _run(["kubectl", "get", "applications", "-n", "argocd", "-o", "json"], env=env)
    if rc != 0:
        report(False, "argocd/applications", err)
    else:
        apps = json.loads(out).get("items", [])
        unhealthy = [
            f"{a['metadata']['name']}({a.get('status', {}).get('sync', {}).get('status')}/{a.get('status', {}).get('health', {}).get('status')})"
            for a in apps
            if a.get("status", {}).get("health", {}).get("status") not in ("Healthy", "Progressing")
        ]
        report(not unhealthy, "argocd/applications", f"{len(apps)} apps healthy" if not unhealthy else f"unhealthy={unhealthy}")

    # 5. Workload Pods & ExternalSecrets
    rc, out, err = _run(["kubectl", "get", "externalsecrets", "-n", namespace, "-o", "json"], env=env)
    if rc != 0:
        report(False, f"eso/{namespace}", err)
    else:
        ess = json.loads(out).get("items", [])
        not_ready = [
            e["metadata"]["name"]
            for e in ess
            if not any(c.get("type") == "Ready" and c.get("status") == "True" for c in e.get("status", {}).get("conditions", []))
        ]
        report(len(ess) >= 1 and not not_ready, f"eso/{namespace}", f"{len(ess)} SecretSynced" if not not_ready else f"not_ready={not_ready}")

    rc, out, err = _run(["kubectl", "get", "pods", "-n", namespace, "-o", "json"], env=env)
    if rc != 0:
        report(False, f"pods/{namespace}", err)
    else:
        pods = [p for p in json.loads(out).get("items", []) if not p.get("metadata", {}).get("deletionTimestamp")]
        not_ready_pods = []
        for p in pods:
            statuses = p.get("status", {}).get("containerStatuses", []) + p.get("status", {}).get("initContainerStatuses", [])
            if not statuses or not all(s.get("ready") for s in statuses):
                not_ready_pods.append(p["metadata"]["name"])
        report(len(pods) >= 1 and not not_ready_pods, f"pods/{namespace}", f"{len(pods)} pods all containers Ready" if not not_ready_pods else f"not_ready={not_ready_pods}")

    return 0 if failures == 0 else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Check GKE Autopilot + Cloud Service Mesh health")
    parser.add_argument("--project", required=True, help="GCP Project ID")
    parser.add_argument("--namespace", default="cloud-boot-app", help="Workload namespace")
    parser.add_argument("--kubeconfig", default=os.environ.get("KUBECONFIG"), help="Path to kubeconfig")
    args = parser.parse_args()
    return check_cluster_health(args.project, args.namespace, args.kubeconfig)


if __name__ == "__main__":
    sys.exit(main())
