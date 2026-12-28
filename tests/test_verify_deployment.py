import base64
import json
import sys
from pathlib import Path
import unittest
from unittest import mock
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
            if "app=audit-service" in key:
                return json.dumps({
                    "items": [{
                        "spec": {
                            "containers": [{
                                "name": "audit-service",
                                "image": "us-central1-docker.pkg.dev/test-proj/three-service-mesh-dev-apps/audit-service:v0.1.0",
                            }]
                        },
                        "status": {
                            "containerStatuses": [
                                {"name": "audit-service", "ready": True},
                                {"name": "istio-proxy", "ready": True},
                            ]
                        },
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
        # AWS remains unchanged (no probe pods); GCP now runs both negative probes like local.
        aws_runner = FakeRunner()
        self._run(aws_runner, "aws")
        self.assertEqual(aws_runner.manifests, {})

        gcp_runner = FakeRunner()
        names = [r.name for r in self._run(gcp_runner, "gcp")]
        self.assertIn("negative/plaintext-rejected", names)
        self.assertIn("negative/unauthorized-identity-403", names)
        self.assertIn(vd.PLAINTEXT_PROBE, gcp_runner.manifests)
        self.assertIn(vd.MESHED_PROBE, gcp_runner.manifests)
        for probe in (vd.PLAINTEXT_PROBE, vd.MESHED_PROBE):
            deletes = [c for c in gcp_runner.calls if c[:3] == ["delete", "pod", probe]]
            self.assertEqual(len(deletes), 2)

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

    def test_gcp_accepts_asm_managed_revision_label(self):
        runner = FakeRunner({
            "get ns cloud-boot-app": json.dumps({"metadata": {"labels": {"istio.io/rev": "asm-managed"}}})
        })
        names = [r.name for r in self._run(runner, "gcp")]
        self.assertIn("namespace/cloud-boot-app/istio-injection", names)

    def test_gcp_negative_probes_reject_bad_outcomes(self):
        cases = [
            ({vd.PLAINTEXT_PROBE: {"tcp": True, "outcome": "http", "status": 200}}, "negative/plaintext-rejected"),
            ({vd.PLAINTEXT_PROBE: {"tcp": False, "outcome": "unreachable"}}, "network block"),
            ({vd.PLAINTEXT_PROBE: {"tcp": True, "outcome": "timeout"}}, "negative/plaintext-rejected"),
            ({vd.MESHED_PROBE: {"tcp": True, "outcome": "http", "status": 200, "body": "ok"}}, "negative/unauthorized-identity-403"),
            ({vd.MESHED_PROBE: {"tcp": True, "outcome": "http", "status": 403, "body": "forbidden"}}, "negative/unauthorized-identity-403"),
        ]
        for probes, expected in cases:
            runner = FakeRunner(probes=probes)
            with self.assertRaises(vd.VerificationError) as ctx:
                self._run(runner, "gcp")
            self.assertIn(expected, str(ctx.exception))

    def test_gcp_probe_image_refuses_localhost_fallback(self):
        runner = FakeRunner({"app=audit-service": json.dumps({"items": []})})
        with self.assertRaises(vd.VerificationError) as ctx:
            vd._probe_image("cloud-boot-app", runner.kubectl, env="gcp")
        self.assertIn("refusing localhost fallback", str(ctx.exception))
        # Local keeps its fallback unchanged
        self.assertEqual(vd._probe_image("cloud-boot-app", runner.kubectl, env="local"), vd.DEFAULT_PROBE_IMAGE)

    def test_gcp_probe_manifest_uses_autopilot_sizing_and_lifetime(self):
        manifest = vd._probe_manifest(vd.MESHED_PROBE, "cloud-boot-app", "example/img:v1", True, env="gcp")
        self.assertEqual(manifest["spec"]["activeDeadlineSeconds"], 900)
        container = manifest["spec"]["containers"][0]
        self.assertIn("900", container["command"][2])
        self.assertEqual(container["resources"]["requests"], {"cpu": "250m", "memory": "512Mi"})
        self.assertEqual(container["resources"]["limits"], {"cpu": "500m", "memory": "1Gi"})

    def test_gcp_run_probe_waits_300_attempts(self):
        runner = FakeRunner()
        with patch.object(vd, "_wait_for_probe") as wait_mock:
            vd._run_probe(vd.PLAINTEXT_PROBE, "cloud-boot-app", "example/img:v1", False, runner.kubectl, env="gcp")
        self.assertEqual(wait_mock.call_args.kwargs.get("attempts"), 300)

    def test_admission_denial_is_distinguishable_and_cleans_up(self):
        calls = []

        def fake_kubectl(args):
            calls.append(args)
            if args[0] == "create":
                raise vd.VerificationError("Forbidden: violates Binary Authorization policy")
            return ""

        with self.assertRaises(vd.VerificationError) as ctx:
            vd._run_probe(vd.PLAINTEXT_PROBE, "cloud-boot-app", "example/img:v1", False, fake_kubectl, env="gcp")
        self.assertIn("admission denied", str(ctx.exception))
        self.assertEqual(calls[-1][:3], ["delete", "pod", vd.PLAINTEXT_PROBE])

    def test_image_pull_backoff_fails_immediately(self):
        pull_err = json.dumps({
            "status": {
                "containerStatuses": [{
                    "name": "probe",
                    "state": {"waiting": {"reason": "ImagePullBackOff", "message": "403 Forbidden"}},
                }]
            }
        })
        runner = FakeRunner({f"get pod {vd.PLAINTEXT_PROBE}": pull_err})
        with self.assertRaises(vd.VerificationError) as ctx:
            vd._wait_for_probe(vd.PLAINTEXT_PROBE, "cloud-boot-app", False, runner.kubectl, attempts=3)
        self.assertIn("ImagePullBackOff", str(ctx.exception))

    def test_unschedulable_only_fails_at_timeout(self):
        pending = json.dumps({
            "status": {
                "phase": "Pending",
                "conditions": [{
                    "type": "PodScheduled",
                    "status": "False",
                    "reason": "Unschedulable",
                    "message": "0/1 nodes available: scaling up",
                }],
            }
        })
        started = json.dumps({
            "status": {
                "containerStatuses": [
                    {"name": "probe", "state": {"running": {}}},
                    {"name": "istio-proxy", "ready": True},
                ]
            }
        })
        seq = iter([pending, started])
        with patch.object(vd.time, "sleep"):
            vd._wait_for_probe(vd.MESHED_PROBE, "cloud-boot-app", True, lambda _args: next(seq), attempts=3)

        with patch.object(vd.time, "sleep"):
            with self.assertRaises(vd.VerificationError) as ctx:
                vd._wait_for_probe(vd.MESHED_PROBE, "cloud-boot-app", True, lambda _args: pending, attempts=2)
        self.assertIn("Unschedulable", str(ctx.exception))

    def test_missing_sidecar_on_injected_probe_is_distinguishable(self):
        no_sidecar = json.dumps({
            "status": {
                "phase": "Running",
                "containerStatuses": [{"name": "probe", "state": {"running": {}}}],
            }
        })
        with patch.object(vd.time, "sleep"):
            with self.assertRaises(vd.VerificationError) as ctx:
                vd._wait_for_probe(vd.MESHED_PROBE, "cloud-boot-app", True, lambda _args: no_sidecar, attempts=2)
        self.assertIn("missing sidecar", str(ctx.exception))

    def test_gcp_gateway_is_reached_over_https_with_its_own_certificate(self):
        asked = []

        def kubectl(args):
            asked.append(args)
            if args[:3] == ["get", "secret", "gateway-tls"]:
                return base64.b64encode(b"PEM").decode()
            return json.dumps({"status": {"loadBalancer": {"ingress": [{"ip": "198.51.100.7"}]}}})

        with mock.patch.object(vd.ssl, "create_default_context") as create:
            http_fn = vd.gateway_http("gcp", None, kubectl, vd.default_http)
            create.assert_called_once_with(cadata="PEM")
        self.assertIs(http_fn.keywords["context"], create.return_value)
        # The key must never be read
        self.assertNotIn("tls.key", str(asked))
        urls = []
        url, forward = vd.resolve_gateway_url(kubectl, lambda _m, u, _b: urls.append(u) or (200, "ok"), "https")
        self.assertEqual((url, forward, urls), ("https://198.51.100.7", None, ["https://198.51.100.7/healthz"]))

    def test_other_gateways_keep_plain_http(self):
        def no_kubectl(_):
            raise AssertionError("no secret is needed")

        for env, url in (("local", None), ("aws", None), ("gcp", "http://203.0.113.9")):
            self.assertIs(vd.gateway_http(env, url, no_kubectl, vd.default_http), vd.default_http)

    def test_missing_gateway_blames_istio_bucket_only_when_argocd_names_it(self):
        not_found = vd.VerificationError('deployments.apps "istio-gateway" not found (NotFound)')
        with_bucket = json.dumps({
            "status": {
                "conditions": [{
                    "type": "ComparisonError",
                    "message": "failed to fetch https://istio-release.storage.googleapis.com/charts/index.yaml: 403 Forbidden",
                }]
            }
        })
        runner_bucket = FakeRunner({
            "get deploy istio-gateway": not_found,
            "get application istio-gateway": with_bucket,
        })
        with self.assertRaises(vd.VerificationError) as ctx:
            self._run(runner_bucket, "gcp")
        msg = str(ctx.exception)
        self.assertIn("istio-release.storage.googleapis.com", msg)
        self.assertIn("blocked by Helm chart repository", msg)

        without_bucket = json.dumps({
            "status": {
                "conditions": [{
                    "type": "SyncError",
                    "message": "quota exceeded in namespace istio-system",
                }]
            }
        })
        runner_other = FakeRunner({
            "get deploy istio-gateway": not_found,
            "get application istio-gateway": without_bucket,
        })
        with self.assertRaises(vd.VerificationError) as ctx2:
            self._run(runner_other, "gcp")
        msg2 = str(ctx2.exception)
        self.assertIn("quota exceeded", msg2)
        self.assertNotIn("istio-release.storage.googleapis.com", msg2)

        empty_index_msg = (
            "failed to fetch https://istio-release.storage.googleapis.com/charts: "
            "is not a valid chart repository or cannot be reached: empty index.yaml file"
        )
        with_empty_index = json.dumps({
            "status": {
                "conditions": [{
                    "type": "ComparisonError",
                    "message": empty_index_msg,
                }]
            }
        })
        runner_empty = FakeRunner({
            "get deploy istio-gateway": not_found,
            "get application istio-gateway": with_empty_index,
        })
        with self.assertRaises(vd.VerificationError) as ctx3:
            self._run(runner_empty, "gcp")
        msg3 = str(ctx3.exception)
        self.assertIn(empty_index_msg, msg3)
        self.assertIn("blocked by Helm chart repository", msg3)


if __name__ == "__main__":
    unittest.main()
