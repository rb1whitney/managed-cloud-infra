"""Offline checks for the cloud-boot-app database: a pod on the local cluster, a managed instance on AWS and GCP."""

import json
import re
import shutil
import subprocess
import unittest
from unittest import mock

import yaml

import deployments
from test_aws_gitops import ROOT, kustomize
from test_observability import violations

import render_overlay
import set_database_password as sdp


def by_kind(docs, kind, name):
    return next(d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name)


def app_env(docs):
    app = by_kind(docs, "Deployment", "cloud-boot-app")["spec"]["template"]["spec"]["containers"][0]
    return {e["name"]: e.get("value") for e in app["env"]}


def cloud_environments():
    """Every AWS and GCP environment, built from its own tfvars the way a deployment is."""
    for path in sorted(ROOT.glob("workspaces/*/envs/*.tfvars")):
        cloud, env = path.parents[1].name, path.stem
        components = json.loads(re.search(r"^app_components *= *(\[.*\])", path.read_text(), re.M)[1])
        values = getattr(deployments, cloud)(env, components)
        yield f"{cloud} {env}", values, [d for d in yaml.safe_load_all(render_overlay.render(values)) if d]


class TestCloudDatabase(unittest.TestCase):
    def test_every_cloud_environment_uses_its_managed_database(self):
        seen = []
        for name, values, docs in cloud_environments():
            with self.subTest(name):
                env = app_env(docs)
                self.assertEqual(env["SPRING_PROFILES_ACTIVE"], "postgres", "no in-memory database")
                self.assertEqual(env["DATABASE_HOST"], values["database_host"])
                self.assertNotIn("SPRING_JPA_HIBERNATE_DDL_AUTO", env, "Liquibase owns the schema")
                self.assertEqual([d for d in docs if d["kind"] == "StatefulSet"], [], "no database pod")
            seen.append(name)
        self.assertEqual(seen, [f"{c} {e}" for c in ("aws", "gcp") for e in ("dev", "prod", "staging")])

    def test_only_the_app_gets_a_route_to_the_database(self):
        for name, values, docs in cloud_environments():
            with self.subTest(name):
                policy = by_kind(docs, "NetworkPolicy", "cloud-boot-app-database")["spec"]
                self.assertEqual(policy["podSelector"], {"matchLabels": {"app": "cloud-boot-app"}})
                self.assertEqual(policy["egress"], [{"to": [{"ipBlock": {"cidr": values["database_cidr"]}}],
                                                     "ports": [{"protocol": "TCP", "port": 5432}]}])
                entry = by_kind(docs, "ServiceEntry", "cloud-boot-app-database")["spec"]
                self.assertEqual([p["number"] for p in entry["ports"]], [5432])
                if name.startswith("aws"):
                    self.assertEqual(entry["hosts"], [values["database_host"]])
                else:  # an address cannot be a host name in the mesh
                    self.assertEqual((entry["addresses"], entry["endpoints"]),
                                     ([values["database_host"]], [{"address": values["database_host"]}]))

    def test_nothing_is_left_unfilled(self):
        for name, _, docs in cloud_environments():
            self.assertNotIn("set-from-deployment", json.dumps(docs), name)

    def test_without_an_overlay_the_app_has_no_usable_host(self):
        out = subprocess.run(["kubectl", "kustomize", str(ROOT / "gitops-platform/fleet/apps/base/three-service-mesh")],
                             check=True, capture_output=True, text=True).stdout
        env = app_env([d for d in yaml.safe_load_all(out) if d])
        self.assertEqual((env["SPRING_PROFILES_ACTIVE"], env["DATABASE_HOST"]), ("postgres", "set-from-deployment"))


class TestSetPassword(unittest.TestCase):
    PASSWORD = "stored-Passw0rd"

    def run_script(self, cloud, stored):
        calls = []

        def runner(cmd, stdin=None):
            calls.append((cmd, stdin))
            out = ""
            if "list-secret-version-ids" in cmd:
                out = json.dumps({"Versions": [{"VersionStages": ["AWSCURRENT"]}]})
            elif "get-secret-value" in cmd or "access" in cmd:
                out = json.dumps(stored)
            elif "print-access-token" in cmd:
                out = "token\n"
            elif cmd[:3] in (["gcloud", "secrets", "list"], ["gcloud", "secrets", "versions"]):
                out = "found"
            return subprocess.CompletedProcess(cmd, 0, out, "")

        with mock.patch.object(sdp.deployment, "load", return_value=getattr(deployments, cloud)()):
            code = sdp.main([cloud], runner=runner)
        self.assertNotIn(self.PASSWORD, json.dumps([cmd for cmd, _ in calls]), "never on a command line")
        return code, calls

    def test_aws_gets_it_on_standard_input(self):
        code, calls = self.run_script("aws", {"DATABASE_PASSWORD": self.PASSWORD})
        self.assertEqual(code, 0)
        request = next(json.loads(stdin) for cmd, stdin in calls if "modify-db-instance" in cmd)
        self.assertEqual(request, {"DBInstanceIdentifier": "acme-dev-cloud-boot-app", "ApplyImmediately": True,
                                   "MasterUserPassword": self.PASSWORD})

    def test_gcp_creates_the_login_once_then_updates_it(self):
        users = f"{sdp.SQLADMIN}/acme-project/instances/acme-dev-cloud-boot-app-abc123/users"
        for existing, expected in (([], ("POST", users)), ([{"name": "app"}], ("PUT", f"{users}?name=app"))):
            requests = []

            def call(method, url, token, body=None):
                requests.append((method, url, body))
                return {"items": existing} if method == "GET" else {"name": "operation-1"}

            with mock.patch.object(sdp.set_gcp, "__defaults__", (call,)):
                code, _ = self.run_script("gcp", {"DATABASE_PASSWORD": self.PASSWORD})
            self.assertEqual(code, 0)
            self.assertEqual(requests[-1], (*expected, {"name": "app", "password": self.PASSWORD}))

    def test_a_missing_password_changes_nothing(self):
        code, calls = self.run_script("aws", {"APP_API_KEY": "x"})
        self.assertEqual(code, 1)
        self.assertFalse([cmd for cmd, _ in calls if "modify-db-instance" in cmd])


class TestLocalDatabase(unittest.TestCase):
    def test_local_overlay_runs_the_app_against_its_pod(self):
        for overlay in ("local",):
            with self.subTest(overlay):
                docs = kustomize(overlay)
                app = by_kind(docs, "Deployment", "cloud-boot-app")["spec"]["template"]["spec"]["containers"][0]
                env = {e["name"]: e.get("value") for e in app["env"]}
                self.assertEqual(env["SPRING_PROFILES_ACTIVE"], "postgres")
                self.assertEqual((env["DATABASE_HOST"], env["DATABASE_USERNAME"]), ("postgres", "app"))
                self.assertNotIn("SPRING_JPA_HIBERNATE_DDL_AUTO", env, "Liquibase owns the schema")

                db = by_kind(docs, "StatefulSet", "postgres")
                container = db["spec"]["template"]["spec"]["containers"][0]
                db_env = {e["name"]: e for e in container["env"]}
                self.assertEqual(db_env["POSTGRES_PASSWORD"]["valueFrom"]["secretKeyRef"],
                                 {"name": "cloud-boot-app-secrets", "key": "DATABASE_PASSWORD"})
                self.assertEqual(db_env["POSTGRES_DB"]["value"], env["DATABASE_NAME"])
                self.assertTrue(db["spec"]["volumeClaimTemplates"])
                self.assertTrue(container["securityContext"]["readOnlyRootFilesystem"])

    @unittest.skipUnless(shutil.which("opa"), "opa not installed")
    def test_database_passes_the_admission_policy(self):
        self.assertEqual(violations(by_kind(kustomize("local"), "StatefulSet", "postgres")), [])

    def test_only_the_app_may_reach_the_database(self):
        policy = by_kind(kustomize("local"), "AuthorizationPolicy", "postgres-allow-app")["spec"]
        self.assertEqual(policy["selector"]["matchLabels"], {"app": "postgres"})
        self.assertEqual(policy["rules"], [{
            "from": [{"source": {"principals": ["cluster.local/ns/cloud-boot-app/sa/cloud-boot-app"]}}],
            "to": [{"operation": {"ports": ["5432"]}}],
        }])

    def test_teardown_removes_the_database_before_its_volume(self):
        for name in ("pre_destroy_aws.sh", "pre_destroy_gcp.sh"):
            text = (ROOT / "bin" / name).read_text()
            sts = text.find("delete sts --all -n cloud-boot-app")
            self.assertGreater(sts, -1, name)
            self.assertLess(sts, text.find("delete pvc"), name)


if __name__ == "__main__":
    unittest.main()
