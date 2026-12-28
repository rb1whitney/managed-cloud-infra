"""Names of a deployment come from tfvars. Nothing in bin/ or gitops-platform/ may build one itself."""

import json
import re
import subprocess
import tempfile
import unittest

import yaml

import deployments
from deployments import ROOT

import render_overlay

NAME = "three-service-mesh"


def rendered(values):
    return [doc for doc in yaml.safe_load_all(render_overlay.render(values)) if doc]


class TestNames(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = tmp.name

    def test_a_renamed_project_leaves_no_old_name_in_the_manifests(self):
        for values in (deployments.aws(), deployments.gcp(), deployments.aws("qa", ["sizes/large", "zone-spread"])):
            text = render_overlay.render(values)
            for old in (NAME, "example", "set-from-deployment", "localhost:5000", "us-east-2", "us-central1"):
                self.assertNotIn(old, text, values["cloud"])
            images = {d["spec"]["template"]["spec"]["containers"][0]["image"]
                      for d in rendered(values) if d["kind"] == "Deployment"}
            self.assertEqual(images, {f"{values['registry']}/{name}:v9.9.9" for name in values["services"]})

    def test_the_values_themselves_never_reach_the_cluster(self):
        for values in (deployments.aws(), deployments.gcp()):
            self.assertNotIn("deployment", [d["metadata"]["name"] for d in rendered(values) if d["kind"] == "ConfigMap"])

    def test_gcp_identities_use_the_project_trust_domain(self):
        rules = [r for d in rendered(deployments.gcp()) if d["kind"] == "AuthorizationPolicy"
                 for r in d["spec"].get("rules", [])]
        principals = [p for r in rules for f in r.get("from", []) for p in f["source"].get("principals", [])]
        self.assertEqual(len(principals), 4)
        self.assertTrue(all(p.startswith("acme-project.svc.id.goog/ns/") for p in principals), principals)

    def test_scripts_and_manifests_do_not_contain_the_project_name(self):
        # Names of the product itself, the same in every deployment
        allowed = {
            "bin/verify_deployment.py": 2,  # ArgoCD application created by the ApplicationSet or Crossplane
            "gitops-platform/fleet/clusters/three-service-mesh-applicationset.yaml": None,
        }
        found = {}
        for path in subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "bin", "gitops-platform", "modules/*.tf",
                                    "compositions", "workspaces/aws*", "workspaces/gcp*", ".agent/skills/*/scripts"],
                                   cwd=ROOT, capture_output=True, text=True, check=True).stdout.split():
            if "/tests/" in path or not (ROOT / path).is_file():
                continue
            text = re.sub(r"(base|fleet/clusters)/three-service-mesh", "", (ROOT / path).read_text())
            count = text.count(NAME)
            if count and allowed.get(path, 0) not in (None, count):
                found[path] = count
        self.assertEqual(found, {})

    def test_tfvars_set_only_declared_variables_and_their_overlays_build(self):
        for path in sorted(ROOT.glob("workspaces/*/envs/*.tfvars")):
            cloud = path.parents[1].name
            declared = set(re.findall(r'^variable "(\w+)"', (path.parents[1] / "variables.tf").read_text(), re.M))
            text = path.read_text()
            self.assertEqual(set(re.findall(r"^(\w+) *=", text, re.M)) - declared, set(), path)
            components = json.loads(re.search(r"^app_components *= *(\[.*\])", text, re.M)[1])
            environment = re.search(r'^environment *= *"(\w+)"', text, re.M)[1]
            self.assertEqual(environment, path.stem)
            self.assertTrue(rendered(getattr(deployments, cloud)(environment, components)), path)

    def test_test_values_match_what_terraform_reports(self):
        for cloud in ("aws", "gcp"):
            keys = set()
            for part in ("modules", "workspaces"):
                text = (ROOT / part / cloud / "outputs.tf").read_text()
                block = text[text.index('output "deployment"'):]
                keys |= set(re.findall(r"^ {4}(\w+) +=", block, re.M))
            self.assertEqual(keys, set(getattr(deployments, cloud)()), cloud)

    def test_wrong_cloud_or_environment_is_refused(self):
        self.assertIn("not 'gcp'", deployments.run(deployments.aws(), self.tmp, "deployment.py", "gcp").stderr)
        refused = deployments.run(deployments.aws(), self.tmp, "deployment.py", "aws", ENV="prod")
        self.assertEqual((refused.returncode, refused.stdout), (1, ""))
        self.assertIn("ENV is 'prod'", refused.stderr)

    def test_a_key_that_is_not_a_plain_name_is_refused(self):
        for bad in ({**deployments.aws(), "x=1; echo PWNED #": "y"}, {**deployments.aws(), "environment": ""}, ["aws"]):
            result = deployments.run(bad, self.tmp, "deployment.py", "aws")
            self.assertEqual((result.returncode, result.stdout), (1, ""), bad)
            self.assertNotIn("Traceback", result.stderr)

    def test_teardown_must_be_told_its_environment(self):
        result = deployments.run(deployments.aws("prod"), self.tmp, "pre_destroy_aws.sh", PATH=f"{self.shims()}:/usr/bin:/bin")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("set ENV", result.stderr)
        self.assertFalse((ROOT / self.tmp / "called").exists())

    def test_a_script_stops_when_the_names_cannot_be_read(self):
        for script in ("init_openbao.sh", "pre_destroy_aws.sh", "render_platform_values.sh", "seed_gateway_cert.sh"):
            result = deployments.run(deployments.aws(), self.tmp, script, PATH=f"{self.shims()}:/usr/bin:/bin", ENV="prod",
                                     ALLOWED_CIDR="203.0.113.10/32")
            self.assertNotEqual(result.returncode, 0, script)
            self.assertFalse((ROOT / self.tmp / "called").exists(), script)

    def shims(self):
        for name in ("aws", "kubectl", "gcloud", "openssl"):
            path = ROOT / self.tmp / name
            path.write_text(f"#!/bin/sh\ntouch {self.tmp}/called\n")
            path.chmod(0o755)
        return self.tmp

    def test_shell_output_quotes_values(self):
        values = {**deployments.aws(), "gateway_host": "x; touch $(echo pwned)"}
        shell = deployments.run(values, self.tmp, "deployment.py", "aws").stdout
        out = subprocess.run(["bash", "-c", f'{shell}\nprintf %s "$GATEWAY_HOST"'], capture_output=True, text=True, cwd=self.tmp)
        self.assertEqual(out.stdout, "x; touch $(echo pwned)")
        self.assertEqual(json.loads(json.dumps(values))["services"], deployments.SERVICES)


if __name__ == "__main__":
    unittest.main()
