import base64
import json
import sys
from pathlib import Path
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bin"))

import verify_deployment as vd  # noqa: E402


class FakeRunner:
    """Mock kubectl + HTTP runner for deterministic verification tests."""

    def __init__(self, overrides: dict | None = None, probes: dict | None = None):
        self.overrides = overrides or {}
        self.probes = {
            vd.PLAINTEXT_PROBE: {"tcp": True, "outcome": "reset"},
            vd.MESHED_PROBE: {"tcp": True, "outcome": "http", "status": 403, "body": "RBAC: access denied"},
            **(probes or {}),
        }
        self.manifests: dict[str, dict] = {}
        self.calls: list[list[str]] = []

    def kubectl(self, args: list[str]) -> str:
        self.calls.append(args)
        key = " ".join(args)
        if args[0] == "create":
            manifest = json.loads(Path(args[2]).read_text())
            self.manifests[manifest["metadata"]["name"]] = manifest
            return ""
        if args[0] == "delete":
            return ""
        if args[0] == "exec":
            val = self.probes[args[1]]
            if isinstance(val, Exception):
                raise val
            return json.dumps(val)
        for pattern, val in self.overrides.items():
            if pattern in key:
                if isinstance(val, Exception):
                    raise val
                return val

        if args[:2] == ["get", "deploy"]:
            return json.dumps({"status": {"availableReplicas": 1}})
        if args[:2] == ["get", "mutatingwebhookconfiguration"]:
            return json.dumps({"webhooks": [{"name": "rev.object.sidecar-injector.istio.io"}]})
        if args[:2] == ["get", "ns"]:
            return json.dumps({"metadata": {"labels": {"istio-injection": "enabled"}}})
        if args[:2] == ["get", "peerauthentication"]:
            return json.dumps({"spec": {"mtls": {"mode": "STRICT"}}})
        if args[:2] == ["get", "authorizationpolicy"]:
            return json.dumps({"metadata": {"name": "audit-service-allow-mesh-callers"}})
        if args[:2] == ["get", "pod"]:
            statuses = [{"name": "probe", "ready": False, "state": {"running": {}}}]
            if args[2] == vd.MESHED_PROBE:
                statuses.append({"name": "istio-proxy", "ready": True})
            return json.dumps({"status": {"containerStatuses": statuses}})
        if args[:2] == ["get", "pods"]:
            # Native sidecar format (initContainerStatuses) for edge-gateway, classic for others
            if "app=edge-gateway" in key:
                return json.dumps({
                    "items": [{
                        "status": {
                            "containerStatuses": [{"name": "edge-gateway", "ready": True}],
                            "initContainerStatuses": [{"name": "istio-proxy", "ready": True}],
                        }
                    }]
                })
            return json.dumps({
                "items": [{
                    "status": {
                        "containerStatuses": [
                            {"name": "app", "ready": True},
                            {"name": "istio-proxy", "ready": True},
                        ]
                    }
                }]
            })
        if args[:2] == ["get", "clustersecretstore"]:
            return json.dumps({"status": {"conditions": [{"type": "Ready", "status": "True"}]}})
        if args[:2] == ["get", "externalsecret"]:
            return json.dumps({"status": {"conditions": [{"type": "Ready", "status": "True"}]}})
        if args[:2] == ["get", "crd"]:
            return json.dumps({"metadata": {"name": "applications.argoproj.io"}})
        if args[:2] == ["get", "application"]:
            return json.dumps({"status": {"sync": {"status": "Synced"}, "health": {"status": "Healthy"}}})
        if args[:2] == ["get", "svc"]:
            return json.dumps({"status": {"loadBalancer": {"ingress": [{"ip": "192.168.193.1"}]}}})
        if args[:2] == ["get", "secret"]:
            encoded = base64.b64encode(b"test-edge-api-key").decode("ascii")
            return json.dumps({"data": {"EDGE_API_KEY": encoded}})
        raise RuntimeError(f"Unhandled kubectl args: {args}")

    def http_request(
        self,
        method: str,
        url: str,
        body: dict | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, str]:
        if url in self.overrides:
            val = self.overrides[url]
            if isinstance(val, Exception):
                raise val
            return val
        if url.endswith("/healthz"):
            return 200, json.dumps({"status": "ok"})
        if not headers or headers.get("X-API-Key") != "test-edge-api-key":
            return 401, json.dumps({"error": "unauthorized"})
        if url.endswith("/api/events") and method == "POST":
            return 201, json.dumps({"status": "recorded", "entry": {"signed": True}})
        if url.endswith("/api/overview"):
            return 200, json.dumps({
                "service": "edge-gateway",
                "audit_service": {"secret_loaded": True, "count": 1},
                "cloud_boot": {"status": "UP"},
            })
        return 404, "{}"


class TestVerifyDeployment(unittest.TestCase):
    def test_all_checks_pass_for_local_aws_gcp(self):
        for env, expected_store in [
            ("local", "openbao-local"),
            ("aws", "aws-secrets-manager"),
            ("gcp", "gcp-secret-manager"),
        ]:
            runner = FakeRunner()
            results = vd.run_verification(
                env=env,
                namespace="cloud-boot-app",
                gateway_url="http://192.168.193.1",
                kubectl_fn=runner.kubectl,
                http_fn=runner.http_request,
            )
            self.assertTrue(all(r.passed for r in results), f"Failed for {env}: {results}")
            self.assertTrue(any(expected_store in r.name for r in results))

    def test_fails_when_mtls_not_strict(self):
        runner = FakeRunner({"get peerauthentication": json.dumps({"spec": {"mtls": {"mode": "PERMISSIVE"}}})})
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("local", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("STRICT", str(ctx.exception))

    def test_fails_when_istio_proxy_not_ready(self):
        bad_pod = json.dumps({
            "items": [{"status": {"containerStatuses": [{"name": "edge-gateway", "ready": True}]}}]
        })
        runner = FakeRunner({"app=edge-gateway": bad_pod})
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("local", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("istio-proxy", str(ctx.exception))

    def test_fails_when_externalsecret_not_ready(self):
        bad_es = json.dumps({"status": {"conditions": [{"type": "Ready", "status": "False"}]}})
        runner = FakeRunner({"audit-service-secrets": bad_es})
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("aws", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("audit-service-secrets", str(ctx.exception))

    def test_fails_when_secret_not_loaded_in_overview(self):
        runner = FakeRunner({
            "http://192.168.193.1/api/overview": (
                200,
                json.dumps({"audit_service": {"secret_loaded": False}, "cloud_boot": {"status": "UP"}}),
            )
        })
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("local", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("audit_secret_loaded", str(ctx.exception))

    def test_fails_when_edge_api_key_rejected(self):
        runner = FakeRunner()
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification(
                "local",
                "cloud-boot-app",
                "http://192.168.193.1",
                runner.kubectl,
                runner.http_request,
                api_key="wrong-key",
            )
        self.assertIn("401", str(ctx.exception))

    def test_fails_when_audit_event_not_signed(self):
        runner = FakeRunner({
            "http://192.168.193.1/api/events": (201, json.dumps({"status": "recorded", "entry": {"signed": False}}))
        })
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("gcp", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("signed", str(ctx.exception))

    def test_fails_when_argocd_degraded(self):
        runner = FakeRunner({
            "get application": json.dumps({"status": {"sync": {"status": "Synced"}, "health": {"status": "Degraded"}}})
        })
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("local", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("Degraded", str(ctx.exception))

    def test_fails_when_cloud_boot_rejects_the_probe(self):
        runner = FakeRunner()
        runner.overrides["http://192.168.193.1/api/overview"] = (200, json.dumps({
            "secret_loaded": True, "audit_service": {"secret_loaded": True},
            "cloud_boot": {"status_code": 401, "raw": ""},
        }))
        with self.assertRaises(vd.VerificationError):
            vd.run_verification(env="aws", namespace="cloud-boot-app", gateway_url="http://192.168.193.1",
                                kubectl_fn=runner.kubectl, http_fn=runner.http_request)

    def test_fails_when_cloud_boot_unreachable_in_overview(self):
        runner = FakeRunner({
            "http://192.168.193.1/api/overview": (
                502,
                json.dumps({"secret_loaded": True, "audit_service": {"secret_loaded": True}, "cloud_boot": {"status": "error"}}),
            )
        })
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("local", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("e2e/overview", str(ctx.exception))

    def test_fails_cleanly_on_non_json_gateway_error(self):
        runner = FakeRunner({
            "http://192.168.193.1/api/events": (503, "upstream connect error or disconnect/reset before headers")
        })
        with self.assertRaises(vd.VerificationError) as ctx:
            vd.run_verification("local", "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)
        self.assertIn("non-JSON", str(ctx.exception))


class TestNegativeProbes(unittest.TestCase):
    def _run(self, runner: FakeRunner, env: str = "local"):
        return vd.run_verification(env, "cloud-boot-app", "http://192.168.193.1", runner.kubectl, runner.http_request)

    def _assert_fails(self, runner: FakeRunner, expected: str):
        with self.assertRaises(vd.VerificationError) as ctx:
            self._run(runner)
        self.assertIn(expected, str(ctx.exception))

    def test_local_runs_both_probes_and_cleans_up(self):
        runner = FakeRunner()
        names = [r.name for r in self._run(runner)]
        self.assertIn("negative/plaintext-rejected", names)
        self.assertIn("negative/unauthorized-identity-403", names)
        for probe in (vd.PLAINTEXT_PROBE, vd.MESHED_PROBE):
            deletes = [c for c in runner.calls if c[:3] == ["delete", "pod", probe]]
            self.assertEqual(len(deletes), 2)

    def test_cloud_envs_create_no_probe_pods(self):
        for env in ("aws", "gcp"):
            runner = FakeRunner()
            self._run(runner, env)
            self.assertEqual(runner.manifests, {})

    def test_probe_pods_are_netpol_permitted_and_never_ready(self):
        runner = FakeRunner()
        self._run(runner)
        plain = runner.manifests[vd.PLAINTEXT_PROBE]
        meshed = runner.manifests[vd.MESHED_PROBE]
        for manifest in (plain, meshed):
            self.assertEqual(manifest["metadata"]["labels"]["app"], "cloud-boot-app")
            container = manifest["spec"]["containers"][0]
            self.assertEqual(container["readinessProbe"]["exec"]["command"], ["false"])
        self.assertEqual(plain["metadata"]["labels"]["sidecar.istio.io/inject"], "false")
        self.assertNotIn("sidecar.istio.io/inject", meshed["metadata"]["labels"])

    def test_fails_when_plaintext_is_accepted(self):
        runner = FakeRunner(probes={vd.PLAINTEXT_PROBE: {"tcp": True, "outcome": "http", "status": 200}})
        self._assert_fails(runner, "negative/plaintext-rejected")

    def test_network_block_is_not_an_mtls_pass(self):
        runner = FakeRunner(probes={vd.PLAINTEXT_PROBE: {"tcp": False, "outcome": "unreachable"}})
        self._assert_fails(runner, "network block")

    def test_timeout_is_not_an_mtls_pass(self):
        runner = FakeRunner(probes={vd.PLAINTEXT_PROBE: {"tcp": True, "outcome": "timeout"}})
        self._assert_fails(runner, "negative/plaintext-rejected")

    def test_failed_exec_is_not_a_pass_and_still_cleans_up(self):
        runner = FakeRunner(probes={vd.PLAINTEXT_PROBE: vd.VerificationError("kubectl exec failed")})
        self._assert_fails(runner, "exec failed")
        self.assertEqual(runner.calls[-1][:3], ["delete", "pod", vd.PLAINTEXT_PROBE])

    def test_fails_when_disallowed_identity_gets_200(self):
        runner = FakeRunner(probes={vd.MESHED_PROBE: {"tcp": True, "outcome": "http", "status": 200, "body": "{}"}})
        self._assert_fails(runner, "negative/unauthorized-identity-403")

    def test_fails_when_uninjected_probe_got_a_sidecar(self):
        injected = json.dumps({"status": {"containerStatuses": [{"name": "istio-proxy", "ready": True}]}})
        runner = FakeRunner({f"get pod {vd.PLAINTEXT_PROBE}": injected})
        self._assert_fails(runner, "sidecar was injected")

    def test_leftover_probe_pod_does_not_fail_readiness(self):
        leftover = {"metadata": {"labels": {vd.PROBE_LABEL: "true"}}, "status": {}}
        healthy = {"status": {"containerStatuses": [
            {"name": "cloud-boot-app", "ready": True},
            {"name": "istio-proxy", "ready": True},
        ]}}
        runner = FakeRunner({"app=cloud-boot-app": json.dumps({"items": [healthy, leftover]})})
        self.assertTrue(self._run(runner))


if __name__ == "__main__":
    unittest.main()
