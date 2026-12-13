"""Offline checks for the in-cluster PostgreSQL used by dev overlays."""

import shutil
import unittest

from test_aws_gitops import ROOT, kustomize
from test_observability import violations


def by_kind(docs, kind, name):
    return next(d for d in docs if d["kind"] == kind and d["metadata"]["name"] == name)


class TestDatabase(unittest.TestCase):
    def test_dev_overlays_run_the_app_against_postgres(self):
        for overlay in ("local", "aws"):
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

    def test_overlays_without_the_database_are_unchanged(self):
        for overlay in ("aws-staging", "gcp", "gcp-staging"):
            self.assertFalse([d for d in kustomize(overlay) if d["kind"] == "StatefulSet"], overlay)

    def test_teardown_removes_the_database_before_its_volume(self):
        for name in ("pre_destroy_aws.sh", "pre_destroy_gcp.sh"):
            text = (ROOT / "bin" / name).read_text()
            sts = text.find("delete sts --all -n cloud-boot-app")
            self.assertGreater(sts, -1, name)
            self.assertLess(sts, text.find("delete pvc"), name)


if __name__ == "__main__":
    unittest.main()
