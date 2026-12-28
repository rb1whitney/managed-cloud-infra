"""Offline checks that everything touching GCP secrets agrees on their names (no cluster, no GCP)."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

import deployments
from deployments import ROOT

import generate_secrets as gs
import render_overlay

FAKE_GCLOUD = """#!/usr/bin/env python3
import json, os, sys
stdin = "" if sys.stdin.isatty() else sys.stdin.read()
with open(os.environ["CALLS"], "a") as log:
    log.write(json.dumps([sys.argv[1:], stdin]) + "\\n")
sys.exit(int(os.environ["DESCRIBE_EXIT"]) if "describe" in sys.argv else 0)
"""


class TestGcpSecretNames(unittest.TestCase):
    def test_manifests_ask_for_the_names_terraform_allows(self):
        for env in ("dev", "staging"):
            docs = yaml.safe_load_all(render_overlay.render(deployments.gcp(env)))
            synced = [d for d in docs if d and d["kind"] == "ExternalSecret"]
            keys = {i["remoteRef"]["key"] for d in synced for i in d["spec"]["data"]}
            self.assertEqual(keys, {f"acme-{env}-{name}" for name in (
                "edge-gateway", "cloud-boot-app", "audit-service", "gateway-tls")})

    def test_the_secret_tool_writes_those_names(self):
        calls = []

        def runner(cmd, stdin=None):
            calls.append(cmd)
            return subprocess.CompletedProcess(cmd, 0, "", "")

        gs.apply(gs.load_config(ROOT / "config/secrets.json"), "gcp", names=deployments.gcp("staging"),
                 only=["edge-gateway"], runner=runner)
        self.assertEqual(calls[-1][:4], ["gcloud", "secrets", "create", "acme-staging-edge-gateway"])

    def test_the_gateway_certificate_is_stored_where_the_gateway_looks(self):
        for describe_exit, verb in (("1", ["secrets", "create"]), ("0", ["secrets", "versions", "add"])):
            with tempfile.TemporaryDirectory() as tmp:
                tmp = Path(tmp)
                (tmp / "gcloud").write_text(FAKE_GCLOUD)
                (tmp / "gcloud").chmod(0o755)
                result = deployments.run(deployments.gcp(), tmp, "seed_gateway_cert.sh", "gcp", HOME=str(tmp),
                                         PATH=f"{tmp}:{os.environ['PATH']}", CALLS=str(tmp / "calls"),
                                         DESCRIBE_EXIT=describe_exit)
                self.assertEqual(result.returncode, 0, result.stderr)
                args, stdin = json.loads((tmp / "calls").read_text().splitlines()[-1])
                self.assertEqual(args[:len(verb) + 1], [*verb, "acme-dev-gateway-tls"])
                self.assertEqual(set(json.loads(stdin)), {"crt", "key"})
                self.assertNotIn("PRIVATE KEY", " ".join(args))


if __name__ == "__main__":
    unittest.main()
