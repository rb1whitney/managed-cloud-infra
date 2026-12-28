#!/usr/bin/env python3
"""Prove an EKS and a GKE cluster in separate accounts can work together safely, both ways:
mutual TLS between Envoy sidecars, and access to the other account without any stored key."""

import argparse
import contextlib
import ipaddress
import json
import subprocess
import sys
import tempfile
import time
from dataclasses import asdict, dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIDES = ("aws", "gcp")
NAMESPACE = "xcloud-mtls"
PORT = 8443
# Between the clouds: the one outbound port the GCP network already allows
PUBLIC_PORT = 443
# Envoy distroless-v1.40.2 and Python 3.12, pinned so both clouds run the same bytes
ENVOY_IMAGE = "docker.io/envoyproxy/envoy@sha256:09ca6f2140a61ad8df11779a4a30d52b48433d444466328494f9188c9c35eded"
AGENT_IMAGE = "docker.io/library/python@sha256:3ed2b2d6f92e4b4fce1ae0ea0e6759f05799626387ec288962e947565ab7d3dc"
REFUSED = ("none", "rogue-ca", "wrong-identity", "expired", "plaintext")
NETWORK_FAILURES = ("unreachable", "timeout", "dropped")
DENIED = {"forbidden-secret": "read", "impostor": "login", "wrong-audience": "login"}
CERT_LIFETIME_DAYS = 1


class XCloudError(RuntimeError):
    pass


@dataclass(frozen=True)
class Check:
    name: str
    passed: bool
    detail: str


def identity(side: str) -> str:
    return f"spiffe://xcloud.test/{side}/{NAMESPACE}"


def other(side: str) -> str:
    return SIDES[1 - SIDES.index(side)]


def run(cmd: list[str], stdin: str | None = None, timeout: int = 60) -> str:
    try:
        done = subprocess.run(cmd, input=stdin, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise XCloudError(f"{cmd[0]} did not finish: {exc}") from exc
    if done.returncode:
        raise XCloudError(f"{' '.join(cmd[:6])} failed: {done.stderr.strip()[:600]}")
    return done.stdout


# --- certificates ---------------------------------------------------------------------------------


def _make_ca(folder: Path, name: str) -> None:
    run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
         "-days", str(CERT_LIFETIME_DAYS), "-subj", f"/CN={name}",
         "-keyout", str(folder / f"{name}.key"), "-out", str(folder / f"{name}.crt")])


def _issue(ca: Path, ca_name: str, target: Path, uri: str, expired: bool = False) -> None:
    request, extensions = ca / "request.csr", ca / "extensions.cnf"
    run(["openssl", "req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
         "-subj", "/CN=xcloud", "-keyout", f"{target}.key", "-out", str(request)])
    extensions.write_text(
        f"subjectAltName=critical,URI:{uri}\nextendedKeyUsage=serverAuth,clientAuth\n"
        "basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
    )
    issuer, key = str(ca / f"{ca_name}.crt"), str(ca / f"{ca_name}.key")
    if not expired:
        run(["openssl", "x509", "-req", "-in", str(request), "-CA", issuer, "-CAkey", key,
             "-extfile", str(extensions), "-days", str(CERT_LIFETIME_DAYS), "-out", f"{target}.crt"])
        return
    # `openssl x509` can only set a past start date since 3.4; `openssl ca` always could
    config = ca / "expired.cnf"
    (ca / "index.txt").write_text("")
    config.write_text(
        f"[ca]\ndefault_ca=past\n[past]\ndatabase={ca / 'index.txt'}\nnew_certs_dir={ca}\n"
        "rand_serial=yes\ndefault_md=sha256\npolicy=names\n[names]\ncommonName=supplied\n"
    )
    run(["openssl", "ca", "-batch", "-notext", "-config", str(config), "-in", str(request), "-cert", issuer,
         "-keyfile", key, "-extfile", str(extensions), "-startdate", "20200101000000Z",
         "-enddate", "20200102000000Z", "-out", f"{target}.crt"])


def issue_certificates(folder: Path) -> None:
    """Write one folder per side. CA keys stay in a folder that is never deployed."""
    authority = folder / "authority"
    authority.mkdir(mode=0o700)
    _make_ca(authority, "ca")
    _make_ca(authority, "rogue")
    for side in SIDES:
        mine = folder / side
        mine.mkdir()
        (mine / "ca.crt").write_text((authority / "ca.crt").read_text())
        _issue(authority, "ca", mine / "own", identity(side))
        _issue(authority, "ca", mine / "expired", identity(side), expired=True)
        _issue(authority, "ca", mine / "wrong-identity", f"spiffe://xcloud.test/{side}/someone-else")
        _issue(authority, "rogue", mine / "rogue-ca", identity(side))


# --- Envoy ----------------------------------------------------------------------------------------


def _tls_context(expected: str) -> dict:
    return {
        # Envoy clients stop at TLS 1.2 unless the maximum is raised as well
        "tls_params": {"tls_minimum_protocol_version": "TLSv1_3", "tls_maximum_protocol_version": "TLSv1_3"},
        "tls_certificates": [{"certificate_chain": {"filename": "/certs/own.crt"},
                              "private_key": {"filename": "/certs/own.key"}}],
        "validation_context": {
            "trusted_ca": {"filename": "/certs/ca.crt"},
            "match_typed_subject_alt_names": [{"san_type": "URI", "matcher": {"exact": expected}}],
        },
    }


def _listener(name: str, address: str, port: int, cluster: str, tls: dict | None = None) -> dict:
    manager = {
        "@type": "type.googleapis.com/envoy.extensions.filters.network"
                 ".http_connection_manager.v3.HttpConnectionManager",
        "stat_prefix": name,
        "forward_client_cert_details": "SANITIZE_SET",
        "set_current_client_cert_details": {"uri": True},
        "route_config": {"virtual_hosts": [{"name": name, "domains": ["*"],
                                            "routes": [{"match": {"prefix": "/"}, "route": {"cluster": cluster}}]}]},
        "http_filters": [{"name": "envoy.filters.http.router", "typed_config": {
            "@type": "type.googleapis.com/envoy.extensions.filters.http.router.v3.Router"}}],
    }
    if not tls:
        # Tell the local caller why TLS to the peer failed; never tell the outside
        manager["local_reply_config"] = {"body_format": {"text_format_source": {
            "inline_string": "%LOCAL_REPLY_BODY% %UPSTREAM_TRANSPORT_FAILURE_REASON%"}}}
    chain: dict = {"filters": [{"name": "envoy.filters.network.http_connection_manager", "typed_config": manager}]}
    if tls:
        chain["transport_socket"] = {"name": "envoy.transport_sockets.tls", "typed_config": {
            "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.DownstreamTlsContext",
            "require_client_certificate": True, "common_tls_context": tls}}
    return {"name": name, "address": {"socket_address": {"address": address, "port_value": port}},
            "filter_chains": [chain]}


def _cluster(name: str, host: str, port: int, tls: dict | None = None) -> dict:
    cluster = {
        "name": name, "type": "STRICT_DNS", "connect_timeout": "5s",
        "load_assignment": {"cluster_name": name, "endpoints": [{"lb_endpoints": [{"endpoint": {
            "address": {"socket_address": {"address": host, "port_value": port}}}}]}]},
    }
    if tls:
        cluster["transport_socket"] = {"name": "envoy.transport_sockets.tls", "typed_config": {
            "@type": "type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext",
            "common_tls_context": tls}}
    return cluster


def envoy_config(side: str, peer: str, peer_host: str, peer_port: int) -> dict:
    expected = identity(peer)
    return {"static_resources": {
        "listeners": [
            _listener("inbound", "0.0.0.0", PORT, "app", _tls_context(expected)),
            _listener("outbound", "127.0.0.1", 9000, "peer"),
            # Same peer, but expecting an identity it does not have: proves the client side checks too
            _listener("outbound-wrong", "127.0.0.1", 9001, "peer-wrong"),
        ],
        "clusters": [
            _cluster("app", "127.0.0.1", 8080),
            _cluster("peer", peer_host, peer_port, _tls_context(expected)),
            _cluster("peer-wrong", peer_host, peer_port, _tls_context(f"{expected}-not")),
        ],
    }}


# --- verdict --------------------------------------------------------------------------------------


def caller_identities(header: str) -> list[str]:
    """Every URI in Envoy's client-certificate header; a forged extra entry shows up as a second one."""
    fields = header.replace(",", ";").split(";")
    return [field.removeprefix("URI=") for field in fields if field.startswith("URI=")]


def judge(source: str, target: str, results: dict) -> list[Check]:
    """A refusal counts only if the good certificate got through on the same path in the same run."""
    checks = []

    def record(name: str, passed: bool) -> None:
        checks.append(Check(f"{source}->{target}/{name}", passed, json.dumps(results.get(name, "no result"))[:400]))

    reply = results.get("sidecar", {})
    try:
        body = json.loads(reply.get("body", ""))
    except ValueError:
        body = {}
    record("sidecar", reply.get("status") == 200 and body.get("side") == target
           and caller_identities(str(body.get("caller"))) == [identity(source)])

    wrong = results.get("wrong-server-identity", {})
    record("wrong-server-identity", wrong.get("status") == 503
           and "CERTIFICATE_VERIFY_FAILED" in wrong.get("body", ""))

    path_works = results.get("own", {}).get("status") == 200
    record("own", path_works)
    for name in REFUSED:
        record(name, path_works and results.get(name, {}).get("outcome") == "refused")
    return checks


def judge_access(source: str, target: str, results: dict) -> list[Check]:
    """A denial counts only at the step that should deny, and only if the right token got in."""
    works = results.get("keyless-read") == {"outcome": "read", "value": f"cross-cloud-marker-{target}"}
    verdicts = {"keyless-read": works}
    for name, stage in DENIED.items():
        result = results.get(name, {})
        verdicts[name] = works and result.get("outcome") == "denied" and result.get("stage") == stage
    return [Check(f"{source}->{target}/{name}", passed, json.dumps(results.get(name, "no result"))[:400])
            for name, passed in verdicts.items()]


def token_audience(facts: dict) -> str:
    """What a token must be minted for so that the account described by `facts` accepts it."""
    return "sts.amazonaws.com" if "role_arn" in facts else f"https://iam.googleapis.com/{facts['provider']}"


def read_facts(side: str, path: Path) -> dict:
    """`terraform output -json cross_cloud` of that side's workspace."""
    facts = json.loads(path.read_text())
    wanted = {"aws": ("region", "role_arn", "secret"), "gcp": ("project_id", "provider", "bucket")}[side]
    missing = [k for k in (*wanted, "forbidden_secret", "egress_ips") if not (facts or {}).get(k)]
    if missing:
        raise XCloudError(f"{path} lacks {', '.join(missing)}: is enable_cross_cloud on for {side}?")
    return facts


# --- Kubernetes -----------------------------------------------------------------------------------


def _public_address(value: str) -> str:
    try:
        address = ipaddress.IPv4Address(value)
    except ValueError as exc:
        raise XCloudError(f"peer egress address is not an IPv4 address: {value!r}") from exc
    # is_global is False for the documentation ranges the tests use, so name what must be refused
    if address.is_unspecified or address.is_loopback or any(
        address in ipaddress.ip_network(net) for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
    ):
        raise XCloudError(f"peer egress address must be public: {value}")
    return str(address)


def service_manifest(side: str, peer_egress_ips: list[str]) -> dict:
    if not peer_egress_ips:
        raise XCloudError("no peer egress address: the load balancer would be open to everyone")
    annotations = {
        "service.beta.kubernetes.io/aws-load-balancer-type": "external",
        "service.beta.kubernetes.io/aws-load-balancer-scheme": "internet-facing",
        "service.beta.kubernetes.io/aws-load-balancer-nlb-target-type": "ip",
        # One pod in one zone must still be reachable through every address the NLB publishes
        "service.beta.kubernetes.io/aws-load-balancer-attributes": "load_balancing.cross_zone.enabled=true",
    } if side == "aws" else {}
    spec = {"type": "LoadBalancer", "selector": {"app": NAMESPACE},
            "ports": [{"name": "mtls", "port": PUBLIC_PORT, "targetPort": PORT}],
            "loadBalancerSourceRanges": [f"{_public_address(ip)}/32" for ip in peer_egress_ips]}
    if side == "aws":
        # Only the AWS Load Balancer Controller answers to this class, and it enforces the source range
        spec["loadBalancerClass"] = "service.k8s.aws/nlb"
    else:
        spec["externalTrafficPolicy"] = "Local"
    return {"apiVersion": "v1", "kind": "Service",
            "metadata": {"name": NAMESPACE, "namespace": NAMESPACE, "annotations": annotations}, "spec": spec}


def namespace_manifest() -> dict:
    return {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": NAMESPACE, "labels": {
        "pod-security.kubernetes.io/enforce": "restricted", "istio-injection": "disabled"}}}


def workload_manifests(side: str, peer_host: str, audience: str) -> list[dict]:
    meta = {"name": NAMESPACE, "namespace": NAMESPACE}
    locked = {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "runAsNonRoot": True,
              "runAsUser": 10001, "runAsGroup": 10001, "capabilities": {"drop": ["ALL"]}}
    size = {"cpu": "250m", "memory": "256Mi"}
    config = json.dumps(envoy_config(side, other(side), peer_host, PUBLIC_PORT))
    mounts = [{"name": "config", "mountPath": "/config"}, {"name": "certs", "mountPath": "/certs", "readOnly": True}]
    token = {"name": "token", "mountPath": "/tokens", "readOnly": True}
    containers = [
        {"name": "envoy", "image": ENVOY_IMAGE, "command": ["envoy"],
         "args": ["-c", "/config/envoy.json", "--log-level", "warning"],
         "ports": [{"containerPort": PORT}], "readinessProbe": {"tcpSocket": {"port": PORT}}},
        {"name": "agent", "image": AGENT_IMAGE, "command": ["python3", "/config/agent.py", "serve"],
         "env": [{"name": "SIDE", "value": side}]},
    ]
    for container in containers:
        # Envoy faces the network, so it never sees the token
        own_mounts = [*mounts, token] if container["name"] == "agent" else mounts
        container.update(securityContext=locked, volumeMounts=own_mounts, resources={"requests": size, "limits": size})
    dns = [{"protocol": p, "port": 53} for p in ("UDP", "TCP")]
    return [
        {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": meta, "automountServiceAccountToken": False},
        {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {**meta, "name": "impostor"},
         "automountServiceAccountToken": False},
        {"apiVersion": "v1", "kind": "ConfigMap", "metadata": meta,
         "data": {"envoy.json": config, "agent.py": (ROOT / "xcloud" / "agent.py").read_text()}},
        {"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy", "metadata": meta, "spec": {
            "podSelector": {}, "policyTypes": ["Ingress", "Egress"],
            "ingress": [{"ports": [{"protocol": "TCP", "port": PORT}]}],
            "egress": [{"ports": [{"protocol": "TCP", "port": PUBLIC_PORT}]}, {"ports": dns}]}},
        {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": meta, "spec": {
            "replicas": 1, "selector": {"matchLabels": {"app": NAMESPACE}},
            "template": {
                "metadata": {"labels": {"app": NAMESPACE, "sidecar.istio.io/inject": "false"}},
                "spec": {
                    "serviceAccountName": NAMESPACE,
                    "automountServiceAccountToken": False,
                    "securityContext": {"fsGroup": 10001, "seccompProfile": {"type": "RuntimeDefault"}},
                    "containers": containers,
                    "volumes": [{"name": "config", "configMap": {"name": NAMESPACE}},
                                {"name": "certs", "secret": {"secretName": NAMESPACE, "defaultMode": 0o440}},
                                {"name": "token", "projected": {"defaultMode": 0o440, "sources": [
                                    {"serviceAccountToken": {"audience": audience, "expirationSeconds": 3600,
                                                             "path": "peer"}}]}}],
                }}}},
    ]


@dataclass(frozen=True)
class Cluster:
    side: str
    kubeconfig: str

    def kubectl(self, *args: str, stdin: str | None = None, timeout: int = 60) -> str:
        return run(["kubectl", "--kubeconfig", self.kubeconfig, *args], stdin, timeout)

    def apply(self, *manifests: dict) -> None:
        items = {"apiVersion": "v1", "kind": "List", "items": list(manifests)}
        self.kubectl("apply", "-f", "-", stdin=json.dumps(items))

    def address(self) -> str:
        for _ in range(60):
            service = json.loads(self.kubectl("get", "service", NAMESPACE, "-n", NAMESPACE, "-o", "json"))
            for item in service.get("status", {}).get("loadBalancer", {}).get("ingress", []):
                if item.get("ip") or item.get("hostname"):
                    return item.get("ip") or item["hostname"]
            time.sleep(5)
        raise XCloudError(f"{self.side}: load balancer got no address within 300s")

    def probe(self, host: str) -> dict:
        return json.loads(self.kubectl("exec", f"deploy/{NAMESPACE}", "-n", NAMESPACE, "-c", "agent", "--",
                                       "python3", "/config/agent.py", "probe", host, str(PUBLIC_PORT), timeout=90))


    def access(self, facts: dict) -> dict:
        def token(account: str, audience: str) -> str:
            return self.kubectl("create", "token", account, "-n", NAMESPACE, "--duration=10m",
                                f"--audience={audience}").strip()

        bad = {"impostor": token("impostor", token_audience(facts)), "wrong-audience": token(NAMESPACE, "someone-else")}
        return json.loads(self.kubectl(
            "exec", "-i", f"deploy/{NAMESPACE}", "-n", NAMESPACE, "-c", "agent", "--", "python3", "/config/agent.py",
            "access", stdin=json.dumps({"facts": facts, "bad_tokens": bad}), timeout=90))


def test_clusters(clusters: dict[str, Cluster], facts: dict[str, dict], unreachable: str | None = None) -> list[Check]:
    """Deploy both sides, test both directions, and always remove what was deployed.

    `unreachable` names a side that cannot have a load balancer: nothing can call it, so that
    direction is recorded as not tested, which fails the run."""
    reachable = [side for side in SIDES if side != unreachable]
    for side, cluster in clusters.items():
        # The server's own identity, not its name in a kubeconfig, decides which cloud this is
        nodes = json.loads(cluster.kubectl("get", "nodes", "-o", "json"))["items"]
        scheme = {"aws": "aws://", "gcp": "gce://"}[side]
        if not nodes or not all(n["spec"].get("providerID", "").startswith(scheme) for n in nodes):
            raise XCloudError(f"{cluster.kubeconfig} is not a running {side} cluster")
        if cluster.kubectl("get", "namespace", NAMESPACE, "--ignore-not-found", "-o", "name").strip():
            raise XCloudError(f"{side}: namespace {NAMESPACE} already exists; remove it or let the other run finish")
    try:
        for side, cluster in clusters.items():
            cluster.apply(namespace_manifest())
            if side in reachable:
                cluster.apply(service_manifest(side, facts[other(side)]["egress_ips"]))
        addresses = {side: clusters[side].address() for side in reachable}
        with tempfile.TemporaryDirectory() as tmp:
            issue_certificates(Path(tmp))
            for side, cluster in clusters.items():
                cluster.kubectl("create", "secret", "generic", NAMESPACE, "-n", NAMESPACE,
                                f"--from-file={Path(tmp) / side}")
        for side, cluster in clusters.items():
            cluster.apply(*workload_manifests(
                side, addresses.get(other(side), "peer.invalid"), token_audience(facts[other(side)])))
        for cluster in clusters.values():
            cluster.kubectl("rollout", "status", f"deploy/{NAMESPACE}", "-n", NAMESPACE, "--timeout=420s", timeout=430)
        checks = collect(lambda side: clusters[side].probe(addresses[other(side)]), [other(s) for s in reachable])
        if unreachable:
            checks.append(Check(f"{other(unreachable)}->{unreachable}/mutual-tls", False,
                                f"NOT TESTED: {unreachable} has no load balancer"))
        return checks + collect_access(lambda side: clusters[side].access(facts[other(side)]))
    finally:
        for side, cluster in clusters.items():
            try:
                cluster.kubectl("delete", "namespace", NAMESPACE, "--ignore-not-found", "--timeout=480s", timeout=490)
            except XCloudError as exc:
                print(f"[WARN] {side}: cleanup failed, a load balancer may still be billing: {exc}", file=sys.stderr)


def accepted_bad_credential(results: dict) -> bool:
    """True if any probe that must be refused got in, whatever else went wrong in the same round."""
    return (any(results.get(name, {}).get("outcome") == "http" for name in REFUSED)
            or results.get("wrong-server-identity", {}).get("status") == 200)


def accepted_bad_token(results: dict) -> bool:
    """Reaching the read step means the login worked, even if the read itself then failed."""
    return any(results.get(name, {}).get("outcome") == "read"
               or (stage == "login" and results.get(name, {}).get("stage") == "read")
               for name, stage in DENIED.items())


def collect(probe, callers=SIDES, attempts: int = 12, pause: float = 10) -> list[Check]:
    """New load balancers take minutes to settle, so repeat a round in which the network failed. A bad credential
    that was accepted is an answer, not a network failure, and is never tried again."""
    checks = []
    for side in callers:
        for attempt in range(attempts):
            results = probe(side)
            if accepted_bad_credential(results):
                break
            settled = not any(result.get("outcome") in NETWORK_FAILURES for result in results.values())
            if settled and results["own"].get("status") == 200 and results["sidecar"].get("status") == 200:
                break
            if attempt < attempts - 1:
                time.sleep(pause)
        checks += judge(side, other(side), results)
    return checks


def collect_access(access, attempts: int = 6, pause: float = 10) -> list[Check]:
    """New trust takes a moment to reach every region, so wait for the good path only, never for a denial."""
    checks = []
    for side in SIDES:
        for attempt in range(attempts):
            results = access(side)
            if results["keyless-read"]["outcome"] == "read" or accepted_bad_token(results):
                break
            if attempt < attempts - 1:
                time.sleep(pause)
        checks += judge_access(side, other(side), results)
    return checks


# --- local rehearsal ------------------------------------------------------------------------------


def test_local() -> list[Check]:
    """Both sides on this machine with podman: same images, Envoy config and probes, no cloud."""
    network = "xcloud-local"
    with tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as cleanup:
        folder = Path(tmp)
        issue_certificates(folder)
        run(["podman", "network", "create", network])
        cleanup.callback(run, ["podman", "network", "rm", "-f", network])
        # Runs last to first: agents share the Envoy containers' network, so they must go before them
        for part in ("envoy", "agent"):
            names = [f"xcloud-{side}-{part}" for side in SIDES]
            cleanup.callback(run, ["podman", "rm", "-f", "-t", "0", "--ignore", *names])
        for side in SIDES:
            config = folder / f"{side}-config"
            config.mkdir()
            (config / "envoy.json").write_text(
                json.dumps(envoy_config(side, other(side), f"xcloud-{other(side)}-envoy", PORT)))
            (config / "agent.py").write_text((ROOT / "xcloud" / "agent.py").read_text())
            # Throwaway keys inside a private temporary folder; the container user must be able to read them
            for path in [*config.iterdir(), *(folder / side).iterdir()]:
                path.chmod(0o644)
            common = ["podman", "run", "-d", "--read-only", "--cap-drop=ALL", "--user", "10001:10001",
                      "-v", f"{config}:/config:ro,z", "-v", f"{folder / side}:/certs:ro,z"]
            run([*common, "--name", f"xcloud-{side}-envoy", "--network", network, "--entrypoint", "envoy",
                 ENVOY_IMAGE, "-c", "/config/envoy.json", "--log-level", "warning"])
            run([*common, "--name", f"xcloud-{side}-agent", "--network", f"container:xcloud-{side}-envoy",
                 "-e", f"SIDE={side}", AGENT_IMAGE, "python3", "/config/agent.py", "serve"])
        return collect(lambda side: json.loads(run(
            ["podman", "exec", f"xcloud-{side}-agent", "python3", "/config/agent.py", "probe",
             f"xcloud-{other(side)}-envoy", str(PORT)])), attempts=5, pause=2)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("local", help="rehearse both sides on this machine with podman")
    cloud = commands.add_parser("clusters", help="test a running EKS and GKE cluster")
    for side in SIDES:
        cloud.add_argument(f"--{side}-kubeconfig", required=True)
        cloud.add_argument(f"--{side}-facts", required=True, type=Path,
                           help="file holding `terraform output -json cross_cloud` of that workspace")
    cloud.add_argument("--unreachable", choices=SIDES, help="side that cannot have a load balancer; fails the run")
    parser.add_argument("--output", type=Path, help="also write the evidence as JSON")
    args = parser.parse_args()
    if args.output:
        # A report from an earlier run must not pass for this one
        args.output.unlink(missing_ok=True)
    try:
        if args.command == "local":
            checks = test_local()
        else:
            clusters = {side: Cluster(side, getattr(args, f"{side}_kubeconfig")) for side in SIDES}
            facts = {side: read_facts(side, getattr(args, f"{side}_facts")) for side in SIDES}
            checks = test_clusters(clusters, facts, args.unreachable)
    except (XCloudError, OSError, ValueError, KeyError) as exc:
        print(f"[ERROR] {exc}", file=sys.stderr)
        return 2
    for check in checks:
        print(f"[{'PASS' if check.passed else 'FAIL'}] {check.name} {check.detail}")
    if args.output:
        args.output.write_text(json.dumps({"mode": args.command, "checks": [asdict(c) for c in checks]}, indent=2))
    failed = sum(not c.passed for c in checks)
    print(f"=== {len(checks) - failed}/{len(checks)} checks passed ===")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
