#!/usr/bin/env python3
"""Post-deployment verification for 3-service Istio mesh + ESO secrets (local/aws/gcp)."""

import argparse
import base64
import functools
from dataclasses import dataclass
import json
import os
import ssl
import subprocess
import sys
import tempfile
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
    # exec and delete block on in-cluster work and need more headroom than a get
    limit = 60 if args[0] in ("exec", "delete") else 15
    try:
        proc = subprocess.run(["kubectl", *args], capture_output=True, text=True, check=False, timeout=limit)
    except subprocess.TimeoutExpired as exc:
        raise VerificationError(f"kubectl {' '.join(args[:4])} timed out after {limit}s") from exc
    if proc.returncode != 0:
        raise VerificationError(f"kubectl {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc.stdout


def default_http(
    method: str,
    url: str,
    body: dict | None = None,
    headers: dict[str, str] | None = None,
    context: ssl.SSLContext | None = None,
) -> tuple[int, str]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req_headers: dict[str, str] = {}
    if body is not None:
        req_headers["Content-Type"] = "application/json"
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=5, context=context) as resp:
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


PROBE_LABEL = "verify-deployment/probe"
PLAINTEXT_PROBE = "verify-probe-plaintext"
MESHED_PROBE = "verify-probe-meshed"
DEFAULT_PROBE_IMAGE = "localhost:5000/audit-service:local"
ISTIO_HELM_BUCKET = "istio-release.storage.googleapis.com"
IMAGE_PULL_REASONS = ("ImagePullBackOff", "ErrImagePull", "InvalidImageName")
ADMISSION_ERROR_MARKERS = (
    "forbidden",
    "admission",
    "denied",
    "binary authorization",
    "podsecurity",
    "webhook",
    "gatekeeper",
    "policy",
)
AUTOPILOT_PROBE_REQUESTS = {"cpu": "250m", "memory": "512Mi"}
AUTOPILOT_PROBE_LIMITS = {"cpu": "500m", "memory": "1Gi"}
LOCAL_PROBE_REQUESTS = {"cpu": "10m", "memory": "32Mi"}
LOCAL_PROBE_LIMITS = {"cpu": "100m", "memory": "64Mi"}

# Runs inside a probe pod. A failed TCP connect is reported separately from what happens to the
# request, so a NetworkPolicy block can never pass for mTLS or AuthorizationPolicy enforcement.
PROBE_SCRIPT = """
import json, socket, time
result = {"tcp": False, "outcome": "unreachable"}
for attempt in range(5):
    try:
        sock = socket.create_connection(("audit-service", 8000), timeout=2)
    except OSError as exc:
        result = {"tcp": False, "outcome": "unreachable", "error": repr(exc)}
        time.sleep(1)
        continue
    data = b""
    try:
        sock.sendall(b"GET /events HTTP/1.1\\r\\nHost: audit-service:8000\\r\\nConnection: close\\r\\n\\r\\n")
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                break
            data += chunk
        outcome = "http" if data else "closed"
    except socket.timeout:
        outcome = "http" if data else "timeout"
    except (ConnectionResetError, BrokenPipeError):
        outcome = "http" if data else "reset"
    finally:
        sock.close()
    result = {"tcp": True, "outcome": outcome}
    if outcome == "http":
        head, _, body = data.partition(b"\\r\\n\\r\\n")
        result["status"] = int(head.split()[1])
        result["body"] = body.decode("utf-8", "replace")[:200]
    if result.get("status") != 503:
        break
    time.sleep(1)
print(json.dumps(result))
"""


def _probe_manifest(name: str, namespace: str, image: str, injected: bool, env: str = "local") -> dict:
    # app=cloud-boot-app is what audit-service-netpol admits. It is also a Service selector, so the
    # always-failing readiness probe keeps the pod out of that Service's endpoints.
    labels = {"app": "cloud-boot-app", PROBE_LABEL: "true"}
    annotations = {}
    if not injected:
        labels["sidecar.istio.io/inject"] = "false"
        annotations["sidecar.istio.io/inject"] = "false"
    # GKE Autopilot may need to provision a node before starting the probe, so give the pod
    # a longer lifetime and Autopilot-sized requests/limits on gcp.
    lifetime = 900 if env == "gcp" else 600
    resources = (
        {"requests": AUTOPILOT_PROBE_REQUESTS, "limits": AUTOPILOT_PROBE_LIMITS}
        if env == "gcp"
        else {"requests": LOCAL_PROBE_REQUESTS, "limits": LOCAL_PROBE_LIMITS}
    )
    return {
        "apiVersion": "v1",
        "kind": "Pod",
        "metadata": {"name": name, "namespace": namespace, "labels": labels, "annotations": annotations},
        "spec": {
            "restartPolicy": "Never",
            "activeDeadlineSeconds": lifetime,
            "automountServiceAccountToken": False,
            "securityContext": {"seccompProfile": {"type": "RuntimeDefault"}},
            "containers": [{
                "name": "probe",
                "image": image,
                "imagePullPolicy": "IfNotPresent",
                "command": ["python3", "-c", f"import time; time.sleep({lifetime})"],
                "readinessProbe": {"exec": {"command": ["false"]}},
                "securityContext": {
                    "allowPrivilegeEscalation": False,
                    "readOnlyRootFilesystem": True,
                    "runAsNonRoot": True,
                    "runAsUser": 10001,
                    "runAsGroup": 10001,
                    "capabilities": {"drop": ["ALL"]},
                },
                "resources": resources,
            }],
        },
    }


def _is_admission_error(message: str) -> bool:
    lowered = message.lower()
    return any(marker in lowered for marker in ADMISSION_ERROR_MARKERS)


def _delete_probe(name: str, namespace: str, kubectl_fn: Callable[[list[str]], str]) -> None:
    kubectl_fn(["delete", "pod", name, "-n", namespace, "--ignore-not-found", "--grace-period=1"])


def _wait_for_probe(
    name: str,
    namespace: str,
    injected: bool,
    kubectl_fn: Callable[[list[str]], str],
    attempts: int = 60,
) -> None:
    # The pod never becomes Ready by design, so wait on the individual containers instead.
    last_status: dict = {}
    last_every: list[dict] = []
    for _ in range(attempts):
        pod = json.loads(kubectl_fn(["get", "pod", name, "-n", namespace, "-o", "json"]))
        status = pod.get("status", {})
        last_status = status
        containers = status.get("containerStatuses", [])
        every = [*containers, *status.get("initContainerStatuses", [])]
        last_every = every
        has_proxy = any(c.get("name") == "istio-proxy" for c in every)
        if not injected and has_proxy:
            raise VerificationError(f"probe/{name}: sidecar was injected, plaintext result would be meaningless")
        for c in every:
            waiting = c.get("state", {}).get("waiting", {})
            reason = waiting.get("reason", "")
            if reason in IMAGE_PULL_REASONS:
                detail = waiting.get("message", "")
                raise VerificationError(
                    f"probe/{name}: image pull failed ({reason}) for container {c.get('name')}: {detail}"
                )
        running = any(c.get("name") == "probe" and "running" in c.get("state", {}) for c in containers)
        proxy_ready = any(c.get("name") == "istio-proxy" and c.get("ready") is True for c in every)
        if running and (proxy_ready or not injected):
            return
        time.sleep(1)

    # Only report Unschedulable after timeout: GKE Autopilot may transiently set it while scaling up.
    for cond in last_status.get("conditions", []):
        if cond.get("type") == "PodScheduled" and cond.get("status") == "False" and cond.get("reason") == "Unschedulable":
            raise VerificationError(
                f"probe/{name}: pod remained Unschedulable after {attempts}s: {cond.get('message', '')}"
            )
    if injected and not any(c.get("name") == "istio-proxy" for c in last_every):
        raise VerificationError(
            f"probe/{name}: missing sidecar (istio-proxy) after {attempts}s "
            f"(phase={last_status.get('phase', 'Unknown')})"
        )
    if injected:
        proxy_statuses = [c for c in last_every if c.get("name") == "istio-proxy"]
        if proxy_statuses and not any(c.get("ready") is True for c in proxy_statuses):
            state = proxy_statuses[0].get("state", {})
            raise VerificationError(
                f"probe/{name}: istio-proxy sidecar did not become ready within {attempts}s (state={state})"
            )
    raise VerificationError(
        f"probe/{name}: containers did not start within {attempts}s "
        f"(phase={last_status.get('phase', 'Unknown')})"
    )


def _run_probe(
    name: str,
    namespace: str,
    image: str,
    injected: bool,
    kubectl_fn: Callable[[list[str]], str],
    env: str = "local",
) -> dict:
    attempts = 300 if env == "gcp" else 60
    _delete_probe(name, namespace, kubectl_fn)
    try:
        with tempfile.NamedTemporaryFile("w", suffix=".json") as manifest:
            json.dump(_probe_manifest(name, namespace, image, injected, env=env), manifest)
            manifest.flush()
            try:
                kubectl_fn(["create", "-f", manifest.name, "-n", namespace])
            except VerificationError as exc:
                if _is_admission_error(str(exc)):
                    raise VerificationError(
                        f"probe/{name}: admission denied while creating probe pod: {exc}"
                    ) from exc
                raise
        _wait_for_probe(name, namespace, injected, kubectl_fn, attempts=attempts)
        raw = kubectl_fn(["exec", name, "-n", namespace, "-c", "probe", "--", "python3", "-c", PROBE_SCRIPT])
        try:
            return json.loads(raw)
        except json.JSONDecodeError as exc:
            raise VerificationError(f"probe/{name}: unreadable probe output: {raw[:200]}") from exc
    finally:
        try:
            _delete_probe(name, namespace, kubectl_fn)
        except VerificationError as exc:
            # do not replace the probe's own failure; activeDeadlineSeconds bounds the leftover
            print(f"[WARN] probe cleanup failed: {exc}", file=sys.stderr)


def _probe_image(namespace: str, kubectl_fn: Callable[[list[str]], str], env: str = "local") -> str:
    pods = json.loads(kubectl_fn(["get", "pods", "-n", namespace, "-l", "app=audit-service", "-o", "json"]))
    for pod in pods.get("items", []):
        for container in pod.get("spec", {}).get("containers", []):
            if container.get("name") == "audit-service" and container.get("image"):
                return container["image"]
    if env == "gcp":
        raise VerificationError(
            "negative/probe-image: no deployed audit-service image found in gcp; refusing localhost fallback"
        )
    return DEFAULT_PROBE_IMAGE


def _diagnose_missing_gateway(kubectl_fn: Callable[[list[str]], str], orig_exc: VerificationError) -> str:
    base = f"platform/istio-system/istio-gateway: {orig_exc}"
    try:
        app_obj = json.loads(kubectl_fn(["get", "application", "istio-gateway", "-n", "argocd", "-o", "json"]))
    except VerificationError as app_exc:
        return f"{base}; could not inspect argocd application/istio-gateway: {app_exc}"

    status = app_obj.get("status", {})
    messages: list[str] = []
    for cond in status.get("conditions", []):
        msg = cond.get("message", "")
        if msg:
            messages.append(msg)
    op_msg = status.get("operationState", {}).get("message", "")
    if op_msg:
        messages.append(op_msg)

    argo_err = "; ".join(messages).strip()
    if not argo_err:
        return base
    detail = f"{base}; argocd application/istio-gateway: {argo_err}"
    # Only blame the broken Istio Helm bucket when the ArgoCD error itself names it.
    if ISTIO_HELM_BUCKET in argo_err:
        detail += f" (blocked by Helm chart repository {ISTIO_HELM_BUCKET})"
    return detail


def gateway_http(
    env: str,
    gateway_url: str | None,
    kubectl_fn: Callable[[list[str]], str],
    http_fn: Callable[..., tuple[int, str]],
) -> Callable[..., tuple[int, str]]:
    """The GCP gateway redirects HTTP to HTTPS, so trust exactly the certificate it was given."""
    if env != "gcp" or http_fn is not default_http or (gateway_url or "https://").startswith("http://"):
        return http_fn
    # Only the certificate: the private key stays in the cluster
    encoded = kubectl_fn(["get", "secret", "gateway-tls", "-n", "istio-system", "-o", r"jsonpath={.data.tls\.crt}"])
    if not encoded.strip():
        raise VerificationError("e2e/tls: secret istio-system/gateway-tls has no tls.crt")
    context = ssl.create_default_context(cadata=base64.b64decode(encoded).decode())
    # Called by address, so there is no name to check; the pinned certificate identifies the gateway
    context.check_hostname = False
    context.verify_flags |= ssl.VERIFY_X509_PARTIAL_CHAIN
    return functools.partial(http_fn, context=context)


def resolve_gateway_url(
    kubectl_fn: Callable[[list[str]], str],
    http_fn: Callable[[str, str, dict | None], tuple[int, str]],
    scheme: str = "http",
) -> tuple[str, subprocess.Popen | None]:
    svc = json.loads(kubectl_fn(["get", "svc", "istio-gateway", "-n", "istio-system", "-o", "json"]))
    ingress = svc.get("status", {}).get("loadBalancer", {}).get("ingress", [])
    if ingress:
        host = ingress[0].get("ip") or ingress[0].get("hostname")
        if host:
            try:
                code, _ = http_fn("GET", f"{scheme}://{host}/healthz", None)
                if code == 200:
                    return f"{scheme}://{host}", None
            except VerificationError:
                pass
    port = 443 if scheme == "https" else 80
    pf = subprocess.Popen(
        ["kubectl", "port-forward", "-n", "istio-system", "svc/istio-gateway", f"18080:{port}"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    time.sleep(2)
    return f"{scheme}://127.0.0.1:18080", pf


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
    argocd_app: str | None = None,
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
        try:
            obj = json.loads(kubectl_fn(["get", "deploy", dep, "-n", ns, "-o", "json"]))
        except VerificationError as exc:
            if env == "gcp" and dep == "istio-gateway" and "NotFound" in str(exc):
                raise VerificationError(_diagnose_missing_gateway(kubectl_fn, exc)) from exc
            raise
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
        active_pods = [
            p for p in all_pods
            if not p.get("metadata", {}).get("deletionTimestamp")
            # a probe left behind by an interrupted run is never Ready
            and PROBE_LABEL not in p.get("metadata", {}).get("labels", {})
        ]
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
        app_name = argocd_app or f"three-service-mesh-{env}"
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
        http_fn = gateway_http(env, gateway_url, kubectl_fn, http_fn)
        if not url:
            url, pf_proc = resolve_gateway_url(kubectl_fn, http_fn, "https" if env == "gcp" else "http")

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

    # 7. Negative probes: prove mTLS and L7 authorization are enforced, not just configured
    if env in ("local", "gcp"):
        image = _probe_image(namespace, kubectl_fn, env=env)

        plain = _run_probe(PLAINTEXT_PROBE, namespace, image, False, kubectl_fn, env=env)
        record(
            "negative/plaintext-reachability",
            plain.get("tcp") is True,
            f"TCP to audit-service:8000 failed, a network block is not evidence of mTLS: {plain}",
        )
        record(
            "negative/plaintext-rejected",
            plain.get("outcome") in ("reset", "closed"),
            f"expected the mTLS listener to drop a plaintext request: {plain}",
        )

        meshed = _run_probe(MESHED_PROBE, namespace, image, True, kubectl_fn, env=env)
        record(
            "negative/unauthorized-identity-403",
            meshed.get("status") == 403 and "RBAC: access denied" in meshed.get("body", ""),
            f"expected HTTP 403 RBAC denial for an identity outside the ALLOW list: {meshed}",
        )

    return results


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify 3-service Istio mesh + ESO deployment.")
    parser.add_argument("env", nargs="?", default="local", choices=list(STORE_BY_ENV))
    parser.add_argument("--namespace", default="cloud-boot-app")
    parser.add_argument("--gateway-url", default=None)
    parser.add_argument("--secret-store", default=None)
    parser.add_argument("--api-key", default=None)
    parser.add_argument("--argocd-app", default=None, help="ArgoCD application (default: three-service-mesh-<env>)")
    args = parser.parse_args()

    try:
        results = run_verification(
            env=args.env,
            namespace=args.namespace,
            gateway_url=args.gateway_url,
            secret_store=args.secret_store,
            api_key=args.api_key,
            argocd_app=args.argocd_app,
        )
    except VerificationError as exc:
        print(f"[FAIL] {exc}", file=sys.stderr)
        return 1

    for r in results:
        print(f"[PASS] {r.name} ({r.detail})")
    if args.env == "aws":
        print("[SKIP] negative probes (plaintext and wrong-identity refusals are not tested on aws)")
    print(f"=== ALL {len(results)} POST-DEPLOYMENT CHECKS PASSED ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
