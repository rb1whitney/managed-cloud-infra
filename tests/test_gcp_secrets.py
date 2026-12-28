"""Offline checks that everything touching GCP secrets agrees on their names (no cluster, no GCP)."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "bin"), str(ROOT / "tests")]

import generate_secrets as gs
from test_aws_gitops import kustomize

FAKE_GCLOUD = """#!/usr/bin/env python3
import json, os, sys
stdin = "" if sys.stdin.isatty() else sys.stdin.read()
with open(os.environ["CALLS"], "a") as log:
    log.write(json.dumps([sys.argv[1:], stdin]) + "\\n")
sys.exit(int(os.environ["DESCRIBE_EXIT"]) if "describe" in sys.argv else 0)
"""


class TestGcpSecretNames(unittest.TestCase):
    def test_manifests_ask_for_the_names_terraform_allows(self):
        for overlay, env in (("gcp", "dev"), ("gcp-staging", "staging")):
            synced = [d for d in kustomize(overlay) if d["kind"] == "ExternalSecret"]
            keys = {i["remoteRef"]["key"] for d in synced for i in d["spec"]["data"]}
            self.assertEqual(keys, {f"three-service-mesh-{env}-{name}" for name in (
                "edge-gateway", "cloud-boot-app", "audit-service", "gateway-tls")})

    def test_the_secret_tool_writes_those_names(self):
        calls = []

        def runner(cmd, stdin=None):
            calls.append(cmd)
            return subprocess.CompletedProcess(cmd, 0, "", "")

        gs.apply(gs.load_config(ROOT / "config/secrets.json"), "gcp", env="staging", project="p",
                 only=["edge-gateway"], runner=runner)
        self.assertEqual(calls[-1][:4], ["gcloud", "secrets", "create", "three-service-mesh-staging-edge-gateway"])

    def test_the_gateway_certificate_is_stored_where_the_gateway_looks(self):
        for describe_exit, verb in (("1", ["secrets", "create"]), ("0", ["secrets", "versions", "add"])):
            with tempfile.TemporaryDirectory() as tmp:
                tmp = Path(tmp)
                (tmp / "gcloud").write_text(FAKE_GCLOUD)
                (tmp / "gcloud").chmod(0o755)
                subprocess.run([str(ROOT / "bin/seed_gateway_cert.sh"), "gcp"], check=True, capture_output=True, env={
                    "PATH": f"{tmp}:{os.environ['PATH']}", "HOME": str(tmp), "ENV": "dev", "GCP_PROJECT_ID": "p",
                    "CALLS": str(tmp / "calls"), "DESCRIBE_EXIT": describe_exit})
                args, stdin = json.loads((tmp / "calls").read_text().splitlines()[-1])
                self.assertEqual(args[:len(verb) + 1], [*verb, "three-service-mesh-dev-gateway-tls"])
                self.assertEqual(set(json.loads(stdin)), {"crt", "key"})
                self.assertNotIn("PRIVATE KEY", " ".join(args))


if __name__ == "__main__":
    unittest.main()
