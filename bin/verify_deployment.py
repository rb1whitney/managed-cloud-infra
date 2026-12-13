#!/usr/bin/env python3
"""Post-deployment verification for 3-service Istio mesh + ESO secrets (local/aws/gcp)."""

import argparse
import base64
from dataclasses import dataclass
import json
import os
import subprocess
import sys
import time
from typing import Callable
import urllib.error
import urllib.request


STORE_BY_ENV = {
    "local": "openbao-local",
    "aws": "aws-secrets-manager",
    "gcp": "gcp-secret-manager",
}
SERVICES = ("edge-gateway", "cloud-boot-app", "audit-service")
EXTERNAL_SECRETS = ("edge-gateway-secrets", "cloud-boot-app-secrets", "audit-service-secrets")


class VerificationError(RuntimeError):
    """Raised when a post-deployment check fails."""


@dataclass
class CheckResult:
    name: str
    passed: bool
    detail: str = ""


def default_kubectl(args: list[str]) -> str:
    proc = subprocess.run(["kubectl", *args], capture_output=True, text=True, check=False, timeout=15)
    if proc.returncode != 0:
        raise VerificationError(f"kubectl {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc.stdout


def default_http(
    method: str,
    url: str,
    body: dict | None = None,
    headers: dict[str, str] | None = None,
) -> tuple[int, str]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req_headers: dict[str, str] = {}
    if body is not None:
        req_headers["Content-Type"] = "application/json"
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            return resp.status, resp.read().decode("utf-8")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8", errors="replace")
    except urllib.error.URLError as exc:
        raise VerificationError(f"HTTP {method} {url} failed: {exc.reason}") from exc


def _ready_condition(obj: dict) -> str:
    for cond in obj.get("status", {}).get("conditions", []):
        if cond.get("type") == "Ready":
            return str(cond.get("status", ""))
    return ""


def _pod_ready(pod: dict, app: str) -> tuple[bool, bool]:
    status = pod.get("status", {})
    containers = status.get("containerStatuses", [])
    init_containers = status.get("initContainerStatuses", [])
    app_ok = any(c.get("name") == app and c.get("ready") is True for c in containers) or any(
        c.get("ready") is True and c.get("name") != "istio-proxy" for c in containers
    )
    proxy_ok = any(c.get("name") == "istio-proxy" and c.get("ready") is True for c in [*containers, *init_containers])
    return app_ok, proxy_ok


def resolve_gateway_url(
    kubectl_fn: Callable[[list[str]], str],
    http_fn: Callable[[str, str, dict | None], tuple[int, str]],
) -> tuple[str, subprocess.Popen | None]:
    svc = json.loads(kubectl_fn(["get", "svc", "istio-gateway", "-n", "istio-system", "-o", "json"]))
    ingress = svc.get("status", {}).get("loadBalancer", {}).get("ingress", [])
    if ingress:
        host = ingress[0].get("ip") or ingress[0].get("hostname")
        if host:
            try:
                code, _ = http_fn("GET", f"http://{host}/healthz", None)
                if code == 200:
                    return f"http://{host}", None
            except VerificationError:
                pass
    pf = subprocess.Popen(
        ["kubectl", "port-forward", "-n", "istio-system", "svc/istio-gateway", "18080:80"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    time.sleep(2)
    return "http://127.0.0.1:18080", pf


def _resolve_edge_api_key(
    namespace: str,
    kubectl_fn: Callable[[list[str]], str],
    explicit_key: str | None = None,
) -> str:
    if explicit_key:
        return explicit_key
    env_key = os.environ.get("EDGE_API_KEY", "")
    if env_key:
        return env_key
    sec_obj = json.loads(kubectl_fn(["get", "secret", "edge-gateway-secrets", "-n", namespace, "-o", "json"]))
    raw_b64 = sec_obj.get("data", {}).get("EDGE_API_KEY", "")
    if not raw_b64:
        raise VerificationError("e2e/auth: EDGE_API_KEY missing from edge-gateway-secrets")
    return base64.b64decode(raw_b64).decode("utf-8")


def run_verification(
    env: str,
    namespace: str,
    gateway_url: str | None = None,
    kubectl_fn: Callable[[list[str]], str] = default_kubectl,
    http_fn: Callable[..., tuple[int, str]] = default_http,
    secret_store: str | None = None,
    api_key: str | None = None,
) -> list[CheckResult]:
    if env not in STORE_BY_ENV:
        raise VerificationError(f"Unsupported env '{env}'; expected one of {list(STORE_BY_ENV)}")
    store_name = secret_store or STORE_BY_ENV[env]
    results: list[CheckResult] = []

    def record(name: str, ok: bool, detail: str = "") -> None:
        if not ok:
            raise VerificationError(f"{name}: {detail}")
        results.append(CheckResult(name=name, passed=True, detail=detail))

    # 1. Core platform deployments (gcp uses managed Cloud Service Mesh instead of in-cluster istiod)
    deployments = [("istio-system", "istio-gateway"), ("external-secrets", "external-secrets")]
    if env == "gcp":
        wh_obj = json.loads(kubectl_fn(["get", "mutatingwebhookconfiguration", "istiod-asm-managed", "-o", "json"]))
        wh_count = len(wh_obj.get("webhooks", []))
        record("platform/istio-system/istiod-asm-managed", wh_count >= 1, f"webhooks={wh_count}")
    else:
        deployments.insert(0, ("istio-system", "istiod"))

    for ns, dep in deployments:
        obj = json.loads(kubectl_fn(["get", "deploy", dep, "-n", ns, "-o", "json"]))
        avail = obj.get("status", {}).get("availableReplicas", 0)
        record(f"platform/{ns}/{dep}", avail >= 1, f"availableReplicas={avail}")

    # 2. Namespace Istio injection + STRICT mTLS + AuthorizationPolicy
    ns_obj = json.loads(kubectl_fn(["get", "ns", namespace, "-o", "json"]))
    ns_labels = ns_obj.get("metadata", {}).get("labels", {})
    inj = ns_labels.get("istio-injection")
    rev = ns_labels.get("istio.io/rev")
    record(
        f"namespace/{namespace}/istio-injection",
        inj == "enabled" or rev == "asm-managed",
        f"istio-injection={inj}, istio.io/rev={rev}",
    )

    pa_obj = json.loads(kubectl_fn(["get", "peerauthentication", "default-strict-mtls", "-n", namespace, "-o", "json"]))
    mtls_mode = pa_obj.get("spec", {}).get("mtls", {}).get("mode")
    record("istio/strict-mtls", mtls_mode == "STRICT", f"mode={mtls_mode} (expected STRICT)")

    kubectl_fn(["get", "authorizationpolicy", "audit-service-allow-mesh-callers", "-n", namespace, "-o", "json"])
    record("istio/authorization-policy", True, "audit-service-allow-mesh-callers present")

    # 3. 3-Service Pods + istio-proxy sidecar (check ALL non-terminating pods)
    for app in SERVICES:
        all_pods = json.loads(kubectl_fn(["get", "pods", "-n", namespace, "-l", f"app={app}", "-o", "json"])).get("items", [])
        active_pods = [p for p in all_pods if not p.get("metadata", {}).get("deletionTimestamp")]
        record(f"pod/{app}/exists", len(active_pods) >= 1, f"count={len(active_pods)}")
        pod_states = [_pod_ready(p, app) for p in active_pods]
        all_ok = all(s == (True, True) for s in pod_states)
        detail = "; ".join(f"app_ready={a}, istio-proxy_ready={px}" for a, px in pod_states)
        record(f"pod/{app}/ready", all_ok, detail)

    # 4. ESO ClusterSecretStore + ExternalSecrets
    store_obj = json.loads(kubectl_fn(["get", "clustersecretstore", store_name, "-o", "json"]))
    store_ready = _ready_condition(store_obj)
    record(f"eso/clustersecretstore/{store_name}", store_ready == "True", f"Ready={store_ready}")

    for es in EXTERNAL_SECRETS:
        es_obj = json.loads(kubectl_fn(["get", "externalsecret", es, "-n", namespace, "-o", "json"]))
        es_ready = _ready_condition(es_obj)
        record(f"eso/externalsecret/{es}", es_ready == "True", f"Ready={es_ready}")

    # 5. ArgoCD Application Sync + Health (when ArgoCD CRD exists)
    has_argocd = True
    try:
        kubectl_fn(["get", "crd", "applications.argoproj.io", "-o", "name"])
    except VerificationError:
        has_argocd = False
    if has_argocd:
        app_name = f"three-service-mesh-{env}"
        try:
            app_obj = json.loads(kubectl_fn(["get", "application", app_name, "-n", "argocd", "-o", "json"]))
            sync_status = app_obj.get("status", {}).get("sync", {}).get("status")
            health_status = app_obj.get("status", {}).get("health", {}).get("status")
            record(
                f"argocd/{app_name}",
                sync_status == "Synced" and health_status == "Healthy",
                f"sync={sync_status}, health={health_status}",
            )
        except VerificationError as exc:
            if "NotFound" not in str(exc):
                raise

    # 6. Live E2E HTTP checks via Istio Gateway
    pf_proc = None
    try:
        url = gateway_url
        if not url:
            url, pf_proc = resolve_gateway_url(kubectl_fn, http_fn)

        code, _ = http_fn("GET", f"{url}/healthz", None)
        record("e2e/healthz", code == 200, f"status={code}")

        edge_key = _resolve_edge_api_key(namespace, kubectl_fn, api_key)
        auth_headers = {"X-API-Key": edge_key}

        code, raw_post = http_fn(
            "POST",
            f"{url}/api/events",
            {"actor": f"verify-{env}", "action": "post-deploy-check"},
            auth_headers,
        )
        try:
            post_data = json.loads(raw_post)
        except json.JSONDecodeError as exc:
            raise VerificationError(f"e2e/post-events-signed: non-JSON response (status={code}): {raw_post[:200]}") from exc
        post_ok = code == 201 and post_data.get("status") == "recorded" and post_data.get("entry", {}).get("signed") is True
        record("e2e/post-events-signed", post_ok, f"status={code}, body={raw_post}")

        code, raw_overview = http_fn("GET", f"{url}/api/overview", None, auth_headers)
        try:
            ov = json.loads(raw_overview)
        except json.JSONDecodeError as exc:
            raise VerificationError(f"e2e/overview: non-JSON response (status={code}): {raw_overview[:200]}") from exc
        cb = ov.get("cloud_boot", {})
        # health bodies carry "status"; anything else is wrapped with the upstream status_code
        cb_ok = isinstance(cb, dict) and (cb.get("status") == "UP" or 200 <= cb.get("status_code", 0) < 300)
        ov_ok = (
            code == 200
            and ov.get("audit_service", {}).get("secret_loaded") is True
            and cb_ok
        )
        record(
            "e2e/overview",
            ov_ok,
            f"status={code}, audit_secret_loaded={ov.get('audit_service', {}).get('secret_loaded')}, cloud_boot_ok={cb_ok}",
        )
    finally:
        if pf_proc is not None:
            pf_proc.terminate()

    return results


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify 3-service Istio mesh + ESO deployment.")
    parser.add_argument("env", nargs="?", default="local", choices=list(STORE_BY_ENV))
    parser.add_argument("--namespace", default="cloud-boot-app")
    parser.add_argument("--gateway-url", default=None)
    parser.add_argument("--secret-store", default=None)
    parser.add_argument("--api-key", default=None)
    args = parser.parse_args()

    try:
        results = run_verification(
            env=args.env,
            namespace=args.namespace,
            gateway_url=args.gateway_url,
            secret_store=args.secret_store,
            api_key=args.api_key,
        )
    except VerificationError as exc:
        print(f"[FAIL] {exc}", file=sys.stderr)
        return 1

    for r in results:
        print(f"[PASS] {r.name} ({r.detail})")
    print(f"=== ALL {len(results)} POST-DEPLOYMENT CHECKS PASSED ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
