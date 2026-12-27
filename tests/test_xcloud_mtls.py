import copy
import json
import ssl
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "bin"), str(ROOT / "xcloud")]

import agent  # noqa: E402
import xcloud_mtls as x  # noqa: E402

CALLER = f"By={x.identity('gcp')};Hash=ab12;URI={x.identity('aws')}"  # the shape Envoy really sends
GOOD = {
    "sidecar": {"outcome": "http", "status": 200,
                "body": json.dumps({"side": "gcp", "caller": CALLER})},
    "wrong-server-identity": {"outcome": "http", "status": 503, "body": "CERTIFICATE_VERIFY_FAILED"},
    "own": {"outcome": "http", "status": 200},
    **{name: {"outcome": "refused"} for name in ("none", "rogue-ca", "wrong-identity", "expired", "plaintext")},
}


class TestJudge(unittest.TestCase):
    def failures(self, **changes):
        results = copy.deepcopy(GOOD)
        results.update(changes)
        return [c.name for c in x.judge("aws", "gcp", results) if not c.passed]

    def test_expected_results_pass(self):
        self.assertEqual(self.failures(), [])

    def test_every_accepted_bad_credential_fails(self):
        for name in ("none", "rogue-ca", "wrong-identity", "expired", "plaintext"):
            self.assertEqual(self.failures(**{name: {"outcome": "http", "status": 200}}), [f"aws->gcp/{name}"])

    def test_network_failure_is_never_a_security_pass(self):
        for outcome in ("unreachable", "timeout"):
            self.assertIn("aws->gcp/none", self.failures(none={"outcome": outcome}))

    def test_refusals_prove_nothing_when_the_good_certificate_is_refused_too(self):
        failed = self.failures(own={"outcome": "refused"})
        self.assertIn("aws->gcp/own", failed)
        self.assertIn("aws->gcp/rogue-ca", failed)

    def test_reply_must_come_from_the_peer_and_name_the_caller(self):
        for body in (
            {"side": "aws", "caller": CALLER},
            {"side": "gcp"},
            {"side": "gcp", "caller": f"By={x.identity('aws')};Hash=ab12"},
            {"side": "gcp", "caller": f"URI=spiffe://forged,{CALLER}"},
            {"side": "gcp", "caller": "URI=spiffe://forged"},
            {"side": "gcp", "caller": f"URI={x.identity('aws')}-suffix"},
        ):
            reply = {"outcome": "http", "status": 200, "body": json.dumps(body)}
            self.assertEqual(self.failures(sidecar=reply), ["aws->gcp/sidecar"])

    def test_wrong_server_identity_must_fail_on_the_certificate(self):
        for reply in ({"outcome": "http", "status": 200, "body": "{}"},
                      {"outcome": "http", "status": 503, "body": "connection timeout"}):
            self.assertEqual(self.failures(**{"wrong-server-identity": reply}), ["aws->gcp/wrong-server-identity"])

    def test_missing_result_fails(self):
        results = copy.deepcopy(GOOD)
        del results["expired"]
        self.assertFalse(all(c.passed for c in x.judge("aws", "gcp", results)))


class TestConfig(unittest.TestCase):
    def test_envoy_demands_the_exact_peer_identity_both_ways(self):
        config = x.envoy_config("aws", "gcp", "peer.example", 8443)
        inbound = config["static_resources"]["listeners"][0]["filter_chains"][0]["transport_socket"]["typed_config"]
        self.assertIs(inbound["require_client_certificate"], True)
        peers = [inbound, config["static_resources"]["clusters"][1]["transport_socket"]["typed_config"]]
        for tls in peers:
            sans = tls["common_tls_context"]["validation_context"]["match_typed_subject_alt_names"]
            self.assertEqual(set(tls["common_tls_context"]["tls_params"].values()), {"TLSv1_3"})
            self.assertEqual(sans, [{"san_type": "URI", "matcher": {"exact": x.identity("gcp")}}])

    def test_only_the_mtls_port_leaves_loopback(self):
        config = x.envoy_config("aws", "gcp", "peer.example", 8443)
        exposed = [
            item["address"]["socket_address"]["port_value"]
            for item in config["static_resources"]["listeners"]
            if item["address"]["socket_address"]["address"] != "127.0.0.1"
        ]
        self.assertEqual(exposed, [8443])

    def test_load_balancer_admits_only_the_peer(self):
        for side in x.SIDES:
            service = x.service_manifest(side, ["203.0.113.7"])
            self.assertEqual(service["spec"]["loadBalancerSourceRanges"], ["203.0.113.7/32"])
        self.assertEqual(x.service_manifest("aws", ["203.0.113.7"])["spec"]["loadBalancerClass"], "service.k8s.aws/nlb")
        self.assertNotIn("loadBalancerClass", x.service_manifest("gcp", ["203.0.113.7"])["spec"])
        for bad in ("0.0.0.0", "10.0.0.1", "not-an-ip", ""):
            with self.assertRaises(x.XCloudError):
                x.service_manifest("aws", [bad])

    def test_policy_and_envoy_agree_on_the_public_port(self):
        *_, policy, _ = x.workload_manifests("gcp", "peer.example", "aud")
        self.assertEqual(policy["spec"]["egress"][0]["ports"], [{"protocol": "TCP", "port": 443}])
        self.assertEqual(policy["spec"]["ingress"][0]["ports"], [{"protocol": "TCP", "port": 8443}])
        port = x.service_manifest("aws", ["203.0.113.7"])["spec"]["ports"][0]
        self.assertEqual((port["port"], port["targetPort"]), (443, 8443))
        config = json.loads(x.workload_manifests("gcp", "peer.example", "aud")[2]["data"]["envoy.json"])
        peer = config["static_resources"]["clusters"][1]["load_assignment"]["endpoints"][0]["lb_endpoints"][0]
        self.assertEqual(peer["endpoint"]["address"]["socket_address"], {"address": "peer.example", "port_value": 443})

    def test_pod_fits_the_restricted_profile_and_skips_istio(self):
        pod = x.workload_manifests("gcp", "peer.example", "aud")[-1]["spec"]["template"]
        self.assertEqual(pod["metadata"]["labels"]["sidecar.istio.io/inject"], "false")
        self.assertIs(pod["spec"]["automountServiceAccountToken"], False)
        for container in pod["spec"]["containers"]:
            self.assertIn("@sha256:", container["image"])
            security = container["securityContext"]
            self.assertIs(security["runAsNonRoot"], True)
            self.assertIs(security["allowPrivilegeEscalation"], False)
            self.assertEqual(security["capabilities"], {"drop": ["ALL"]})

    def test_each_side_gets_only_its_own_key_and_never_the_ca_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            x.issue_certificates(Path(tmp))
            for side in x.SIDES:
                names = {p.name for p in (Path(tmp) / side).iterdir()}
                self.assertIn("own.key", names)
                self.assertNotIn("ca.key", names)
            keys = {(Path(tmp) / s / "own.key").read_text() for s in x.SIDES}
            self.assertEqual(len(keys), 2)

    def test_no_peer_address_is_refused_not_left_open(self):
        with self.assertRaises(x.XCloudError):
            x.service_manifest("aws", [])

    def test_only_the_agent_sees_the_token(self):
        spec = x.workload_manifests("aws", "peer.example", "aud")[-1]["spec"]["template"]["spec"]
        self.assertEqual(spec["serviceAccountName"], x.NAMESPACE)
        seen = {c["name"]: [m["name"] for m in c["volumeMounts"]] for c in spec["containers"]}
        self.assertIn("token", seen["agent"])
        self.assertNotIn("token", seen["envoy"])


class TestAccess(unittest.TestCase):
    good = {
        "keyless-read": {"outcome": "read", "value": "cross-cloud-marker-aws"},
        "forbidden-secret": {"outcome": "denied", "stage": "read"},
        "impostor": {"outcome": "denied", "stage": "login"},
        "wrong-audience": {"outcome": "denied", "stage": "login"},
    }

    def failures(self, **changes):
        checks = x.judge_access("gcp", "aws", {**self.good, **changes})
        return [c.name.split("/")[1] for c in checks if not c.passed]

    def test_expected_results_pass(self):
        self.assertEqual(self.failures(), [])

    def test_unexpected_access_wrong_stage_or_network_error_fails(self):
        for name, stage in x.DENIED.items():
            wrong_stage = "read" if stage == "login" else "login"
            for result in ({"outcome": "read", "value": "(withheld)"}, {"outcome": "error", "stage": stage},
                           {"outcome": "denied", "stage": wrong_stage}):
                self.assertEqual(self.failures(**{name: result}), [name])

    def test_denials_prove_nothing_when_nobody_gets_in(self):
        self.assertEqual(len(self.failures(**{"keyless-read": {"outcome": "denied", "stage": "login"}})), 4)

    def test_signature_matches_the_published_aws_example(self):
        credentials = {"AccessKeyId": "AKIDEXAMPLE", "SecretAccessKey": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"}
        headers = {"host": "example.amazonaws.com", "x-amz-date": "20150830T123600Z"}
        signed = agent.sign_aws(credentials, "us-east-1", "service", "GET", headers, b"", "20150830T123600Z")
        self.assertTrue(signed.endswith("5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"), signed)

    def test_only_an_answer_from_the_service_is_a_denial(self):
        facts = {"role_arn": "r", "region": "us-east-2", "secret": "s"}

        def http(code):
            return urllib.error.HTTPError("u", code, "m", {}, mock.Mock(read=lambda *_: b"why"))

        def bad_request(body):
            return urllib.error.HTTPError("u", 400, "m", {}, mock.Mock(read=lambda *_: json.dumps(body).encode()))

        answers = [(http(403), "denied"), (http(503), "error"), (TimeoutError(), "error"), (http(400), "error")]
        # The shapes both clouds really send: only a refusal of this caller counts
        for body, outcome in (
            ({"__type": "AccessDeniedException"}, "denied"),
            ({"Error": {"Code": "InvalidIdentityToken"}}, "denied"),
            ({"error": "unauthorized_client"}, "denied"),
            ({"error": "invalid_grant"}, "denied"),
            ({"__type": "ResourceNotFoundException"}, "error"),
            ({"__type": "ThrottlingException"}, "error"),
            ({"Error": {"Code": "IDPCommunicationError"}}, "error"),
            ({"error": "invalid_target"}, "error"),
            (["unexpected"], "error"),
        ):
            answers.append((bad_request(body), outcome))
        for error, outcome in answers:
            with mock.patch("urllib.request.urlopen", side_effect=error):
                self.assertEqual(agent.attempt(facts, "t")["outcome"], outcome)

    def test_only_a_tls_alert_refuses_a_certificate(self):
        def alert(reason):
            error = ssl.SSLError(1, reason)
            error.reason = reason
            return error

        cases = (
            ("rogue-ca", alert("TLSV1_ALERT_UNKNOWN_CA"), "refused"),
            ("rogue-ca", alert("CERTIFICATE_VERIFY_FAILED"), "dropped"),
            ("rogue-ca", ConnectionResetError(), "dropped"),
            ("rogue-ca", b"", "dropped"),
            ("plaintext", ConnectionResetError(), "refused"),
            ("plaintext", b"", "refused"),
        )
        for credential, answer, outcome in cases:
            sock = mock.Mock()
            sock.recv.side_effect = answer if isinstance(answer, Exception) else [answer]
            context = mock.Mock(wrap_socket=mock.Mock(return_value=sock))
            with mock.patch("socket.create_connection", return_value=sock), \
                    mock.patch("ssl.create_default_context", return_value=context):
                self.assertEqual(agent.direct("h", 1, credential)["outcome"], outcome, (credential, answer))

    def test_a_broken_local_certificate_is_not_a_refusal(self):
        context = mock.Mock()
        context.load_cert_chain.side_effect = ssl.SSLError(1, "PEM lib")
        with mock.patch("socket.create_connection"), mock.patch("ssl.create_default_context", return_value=context):
            self.assertRaises(ssl.SSLError, agent.direct, "h", 1, "rogue-ca")

    def test_a_secret_that_should_be_out_of_reach_is_not_printed(self):
        facts = {"role_arn": "r", "region": "us-east-2", "secret": "s"}
        with mock.patch.object(agent, "login_aws"), mock.patch.object(agent, "read_aws", return_value="hunter2"):
            self.assertEqual(agent.attempt(facts, "t", "other")["value"], "(withheld)")

    def test_facts_from_a_switched_off_toggle_are_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "facts.json"
            path.write_text("null")
            with self.assertRaisesRegex(x.XCloudError, "enable_cross_cloud"):
                x.read_facts("aws", path)

    def test_an_untestable_direction_fails_the_run_and_gets_no_load_balancer(self):
        applied = {side: [] for side in x.SIDES}

        class Fake:
            def __init__(self, side):
                self.side = side

            def kubectl(self, *args, **_):
                scheme = {"aws": "aws://", "gcp": "gce://"}[self.side]
                return json.dumps({"items": [{"spec": {"providerID": scheme}}]}) if args[:2] == ("get", "nodes") else ""

            def apply(self, *manifests):
                applied[self.side] += [m["kind"] for m in manifests]

            def address(self):
                return "198.51.100.1"

            def probe(self, _):
                caller = f"By=x;Hash=ab12;URI={x.identity(self.side)}"
                body = json.dumps({"side": x.other(self.side), "caller": caller})
                return {**GOOD, "sidecar": {"outcome": "http", "status": 200, "body": body}}

            def access(self, facts):
                value = f"cross-cloud-marker-{'aws' if 'role_arn' in facts else 'gcp'}"
                return {**TestAccess.good, "keyless-read": {"outcome": "read", "value": value}}

        facts = {"aws": {"role_arn": "r", "egress_ips": ["203.0.113.7"]},
                 "gcp": {"provider": "p", "egress_ips": ["203.0.113.8"]}}
        for unreachable, failed in ((None, []), ("aws", ["gcp->aws/mutual-tls"])):
            applied.update(aws=[], gcp=[])
            checks = x.test_clusters({s: Fake(s) for s in x.SIDES}, facts, unreachable)
            self.assertEqual([c.name for c in checks if not c.passed], failed)
            self.assertEqual("Service" in applied["aws"], unreachable is None)
            self.assertIn("Service", applied["gcp"])

    def test_only_network_failures_are_retried(self):
        def attempts(first):
            calls = []

            def probe(_):
                calls.append(1)
                return {**GOOD, **(first if len(calls) == 1 else {})}

            return x.collect(probe, ["aws"], attempts=3, pause=0), calls

        for outcome in ("unreachable", "timeout", "dropped"):
            checks, calls = attempts({"wrong-identity": {"outcome": outcome}})
            self.assertEqual((len(calls), [c.name for c in checks if not c.passed]), (2, []))
        checks, calls = attempts({"wrong-identity": {"outcome": "http", "status": 200}})
        self.assertEqual((len(calls), [c.name for c in checks if not c.passed]), (1, ["aws->gcp/wrong-identity"]))

    def test_an_accepted_bad_credential_is_final_even_if_the_network_failed_too(self):
        accepted = {"outcome": "http", "status": 200}
        for name in (*x.REFUSED, "wrong-server-identity"):
            noise = "expired" if name != "expired" else "none"
            rounds = [{**GOOD, name: accepted, noise: {"outcome": "timeout"}}, GOOD]
            checks = x.collect(lambda _: rounds.pop(0), ["aws"], attempts=2, pause=0)
            self.assertEqual(len(rounds), 1, name)
            self.assertIn(f"aws->gcp/{name}", [c.name for c in checks if not c.passed])

    def test_an_accepted_bad_token_is_final_even_if_the_good_login_failed_too(self):
        def good(side):
            value = f"cross-cloud-marker-{x.other(side)}"
            return {**TestAccess.good, "keyless-read": {"outcome": "read", "value": value}}

        for name, accepted in (
            ("impostor", {"outcome": "read"}),
            ("impostor", {"outcome": "denied", "stage": "read"}),
            ("wrong-audience", {"outcome": "read"}),
            ("forbidden-secret", {"outcome": "read"}),
        ):
            calls = []

            def access(side):
                calls.append(side)
                if calls == ["aws"]:
                    return {**good(side), "keyless-read": {"outcome": "error"}, name: accepted}
                return good(side)

            checks = x.collect_access(access, attempts=2, pause=0)
            self.assertEqual(calls, ["aws", "gcp"], name)
            self.assertIn(f"aws->gcp/{name}", [c.name for c in checks if not c.passed])

    def test_a_network_failure_that_never_clears_still_fails(self):
        checks = x.collect(lambda _: {**GOOD, "none": {"outcome": "timeout"}}, ["aws"], attempts=2, pause=0)
        self.assertEqual([c.name for c in checks if not c.passed], ["aws->gcp/none"])
