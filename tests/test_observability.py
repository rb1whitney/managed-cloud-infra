"""Offline checks for the mesh observability stack and the admission policy."""

import json
import shutil
import subprocess
import unittest

import yaml

from test_aws_gitops import GITOPS, kustomize, render_apps

ADDONS = GITOPS / "fleet/apps/addons"
STACK = {"alloy", "prometheus", "jaeger", "grafana", "kiali"}


def aws_apps():
    return render_apps(GITOPS / "values.yaml", GITOPS / "values-aws.yaml")


def load(name):
    return [d for d in yaml.safe_load_all((ADDONS / name).read_text()) if d]


def violations(deployment):
    template = next(d for d in load("gatekeeper-policy.yaml") if d["kind"] == "ConstraintTemplate")
    rego = template["spec"]["targets"][0]["rego"]
    path = ADDONS.parents[3] / "tests/.policy.rego"
    path.write_text(rego)
    try:
        out = subprocess.run(
            ["opa", "eval", "--v0-compatible", "-f", "json", "-d", str(path), "-I",
             "data.k8srequirednonroot.violation"],
            input=json.dumps({"review": {"object": deployment}}),
            check=True, capture_output=True, text=True,
        ).stdout
    finally:
        path.unlink()
    return json.loads(out)["result"][0]["expressions"][0]["value"]


def workload(pod_sc=None, containers=None, init=None):
    spec = {"containers": containers or [{"name": "app"}]}
    if pod_sc is not None:
        spec["securityContext"] = pod_sc
    if init:
        spec["initContainers"] = init
    return {"kind": "Deployment", "spec": {"template": {"spec": spec}}}


def non_root(name, value=True):
    return {"name": name, "securityContext": {"runAsNonRoot": value}}


class TestStack(unittest.TestCase):
    def test_stack_installed_and_retired_addons_gone(self):
        apps = aws_apps()
        self.assertEqual(STACK - set(apps), set())
        self.assertEqual({"grafana-agent", "cnpg-operator"} & set(apps), set())

    def test_gcp_profiles_leave_stack_off(self):
        for profile in ("values-gcp.yaml", "values-gcp-staging.yaml"):
            apps = render_apps(GITOPS / "values.yaml", GITOPS / profile)
            self.assertEqual(STACK & set(apps), set(), profile)

    def test_alloy_scrapes_to_prometheus_and_forwards_traces(self):
        apps = aws_apps()
        config = apps["alloy"]["alloy"]["configMap"]["content"]
        self.assertIn("http://prometheus-server.monitoring.svc.cluster.local/api/v1/write", config)
        self.assertIn("jaeger.monitoring.svc.cluster.local:4317", config)
        self.assertIn("web.enable-remote-write-receiver", apps["prometheus"]["server"]["extraFlags"])
        self.assertIn(4317, [p["port"] for p in apps["alloy"]["alloy"]["extraPorts"]])

    def test_mesh_sends_traces_to_alloy(self):
        mesh = aws_apps()["istiod"]["meshConfig"]
        provider = mesh["extensionProviders"][0]
        self.assertEqual(provider["opentelemetry"]["service"], "alloy.monitoring.svc.cluster.local")
        telemetry = load("mesh-telemetry.yaml")[0]
        self.assertEqual(telemetry["spec"]["tracing"][0]["providers"][0]["name"], provider["name"])

    def test_egress_scope_allows_the_collector(self):
        sidecar = next(d for d in kustomize("aws") if d["kind"] == "Sidecar")
        self.assertIn("monitoring/*", sidecar["spec"]["egress"][0]["hosts"])

    def test_kiali_is_wired_to_every_backend(self):
        services = aws_apps()["kiali"]["external_services"]
        self.assertIn("prometheus-server.monitoring", services["prometheus"]["url"])
        self.assertTrue(services["tracing"]["enabled"])
        self.assertIn("jaeger.monitoring", services["tracing"]["internal_url"])
        self.assertTrue(services["grafana"]["enabled"])
        self.assertIn("grafana.monitoring", services["grafana"]["internal_url"])

    def test_jaeger_stays_readable_by_grafana(self):
        # chart 4.13.1 ships Jaeger 2.20; newer releases break Grafana's Jaeger data source
        values = yaml.safe_load((GITOPS / "values.yaml").read_text())
        self.assertEqual(values["apps"]["jaeger"]["repoVersion"], "4.13.1")

    def test_grafana_password_is_not_in_git(self):
        grafana = aws_apps()["grafana"]
        self.assertEqual(grafana["admin"]["existingSecret"], "grafana-admin")
        self.assertNotIn("adminPassword", grafana)


@unittest.skipUnless(shutil.which("opa"), "opa not installed")
class TestNonRootPolicy(unittest.TestCase):
    def test_constraint_enforces(self):
        constraint = next(d for d in load("gatekeeper-policy.yaml") if d["kind"] == "K8sRequiredNonRoot")
        self.assertEqual(constraint["spec"]["enforcementAction"], "deny")

    def test_rejects_root_deployment(self):
        self.assertEqual(len(violations(workload())), 1)

    def test_rejects_root_init_container(self):
        bad = workload(containers=[non_root("app")], init=[{"name": "setup"}])
        self.assertEqual(len(violations(bad)), 1)

    def test_container_false_overrides_pod_true(self):
        bad = workload(pod_sc={"runAsNonRoot": True}, containers=[non_root("app", False)])
        self.assertEqual(len(violations(bad)), 1)

    def test_accepts_container_or_pod_level_setting(self):
        self.assertEqual(violations(workload(containers=[non_root("app")])), [])
        self.assertEqual(violations(workload(pod_sc={"runAsNonRoot": True})), [])

    def test_current_services_comply(self):
        deployments = [d for d in kustomize("aws") if d["kind"] == "Deployment"]
        self.assertEqual(len(deployments), 3)
        for deployment in deployments:
            self.assertEqual(violations(deployment), [], deployment["metadata"]["name"])

    def test_no_database_operator_resources_left(self):
        resources = yaml.safe_load((ADDONS / "kustomization.yaml").read_text())["resources"]
        self.assertNotIn("postgres-cnpg.yaml", resources)


if __name__ == "__main__":
    unittest.main()
