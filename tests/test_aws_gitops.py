"""Offline checks for the AWS GitOps profiles and teardown script (no cluster, no AWS)."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

import deployments
from deployments import ROOT

import render_overlay

GITOPS = ROOT / "gitops-platform"
PARITY = {"crossplane", "gatekeeper", "openbao", "alloy", "prometheus", "jaeger", "grafana", "kiali"}
DEPLOYMENT = deployments.aws()
ALLOWED_CIDR = "203.0.113.10/32"


def render_apps(*value_files):
    cmd = ["helm", "template", "gitops-platform", str(GITOPS)]
    for f in value_files:
        cmd += ["-f", str(f)]
    out = subprocess.run(cmd, check=True, capture_output=True, text=True).stdout
    apps = {}
    for doc in yaml.safe_load_all(out):
        if doc:
            values = doc["spec"]["source"].get("helm", {}).get("values", "")
            apps[doc["metadata"]["name"]] = yaml.safe_load(values) or {}
    return apps


def kustomize(name):
    out = subprocess.run(
        ["kubectl", "kustomize", str(GITOPS / "fleet/apps/overlays" / name)],
        check=True, capture_output=True, text=True,
    ).stdout
    return [d for d in yaml.safe_load_all(out) if d]


class TestAwsValues(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.runtime = Path(self.tmp.name) / "runtime.yaml"
        values = deployments.run(DEPLOYMENT, self.tmp.name, "render_platform_values.sh", "aws", ALLOWED_CIDR=ALLOWED_CIDR)
        self.assertEqual(values.returncode, 0, values.stderr)
        self.runtime.write_text(values.stdout)
        self.base = GITOPS / "values.yaml"
        self.aws = GITOPS / "values-aws.yaml"

    def test_dev_profile(self):
        apps = render_apps(self.base, self.aws, self.runtime)
        self.assertEqual(PARITY - set(apps), set(), "addons installed on GCP dev must be installed here")
        bao = apps["openbao"]["server"]
        self.assertEqual(bao["ha"]["replicas"], 1)
        self.assertEqual(bao["dataStorage"]["storageClass"], "gp3")
        self.assertEqual(bao["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"], DEPLOYMENT["openbao_role_arn"])
        config = bao["ha"]["raft"]["config"]
        for fragment in ('storage "raft"', 'seal "awskms"', 'kms_key_id = "1111-bao-key"', 'region     = "eu-west-1"'):
            self.assertIn(fragment, config)
        cni = apps["istio-cni"]
        self.assertEqual(cni["cni"]["cniBinDir"], "/opt/cni/bin")
        self.assertNotEqual((cni.get("global") or {}).get("platform"), "gke")
        svc = apps["istio-gateway"]["service"]
        prefix = "service.beta.kubernetes.io/aws-load-balancer-"
        self.assertEqual(svc["annotations"][prefix + "type"], "external")
        self.assertEqual(svc["annotations"][prefix + "nlb-target-type"], "ip")
        self.assertEqual(svc["annotations"][prefix + "scheme"], "internet-facing")
        self.assertEqual(svc["loadBalancerSourceRanges"], ["203.0.113.10/32"])
        self.assertEqual(sorted(p["port"] for p in svc["ports"]), [80, 443], "status port must not be published")
        lbc = apps["aws-load-balancer-controller"]
        self.assertEqual(lbc["vpcId"], "vpc-0abc")
        self.assertEqual(lbc["clusterName"], "acme-dev")
        self.assertEqual(lbc["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"], DEPLOYMENT["aws_lb_controller_role_arn"])
        self.assertEqual(
            apps["external-secrets"]["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"],
            DEPLOYMENT["external_secrets_role_arn"],
        )

    def test_log_shipping_drops_probes_and_collects_kernel_oom(self):
        fb = render_apps(self.base, self.aws, self.runtime)["aws-for-fluent-bit"]
        self.assertEqual(fb["cloudWatchLogs"]["logGroupName"], "/aws/eks/acme-dev/application")
        self.assertFalse(fb["cloudWatchLogs"]["autoCreateGroup"], "Terraform owns the group so it expires")
        self.assertEqual(fb["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"], DEPLOYMENT["fluent_bit_role_arn"])
        self.assertEqual(fb["filter"]["mergeLogKey"], "log_processed")
        self.assertIn("Exclude log /(healthz|readyz)|kube-probe", fb["additionalFilters"])
        self.assertIn("_TRANSPORT=kernel", fb["additionalInputs"])
        # without a machine-id in the container the reader finds nothing unless given the directory
        self.assertRegex(fb["additionalInputs"], r"Path\s+/var/log/journal")

    def test_staging_profile_is_redundant(self):
        apps = render_apps(self.base, self.aws, GITOPS / "values-aws-staging.yaml", self.runtime)
        self.assertEqual(apps["istiod"]["pilot"]["autoscaleMin"], 2)
        self.assertTrue(apps["istiod"]["pilot"]["cni"]["enabled"])
        self.assertEqual(apps["istio-gateway"]["autoscaling"]["minReplicas"], 2)
        self.assertEqual(apps["aws-load-balancer-controller"]["replicaCount"], 2)
        self.assertEqual(apps["openbao"]["server"]["ha"]["replicas"], 3)

    def test_render_script_requires_every_input(self):
        proc = deployments.run(DEPLOYMENT, self.tmp.name, "render_platform_values.sh", "aws", ALLOWED_CIDR="")
        self.assertNotEqual(proc.returncode, 0)


class TestStorageClass(unittest.TestCase):
    def test_gp3_is_the_default_and_encrypted(self):
        sc = yaml.safe_load((GITOPS / "aws-cluster/storageclass.yaml").read_text())
        self.assertEqual(sc["metadata"]["name"], "gp3")
        self.assertEqual(sc["metadata"]["annotations"]["storageclass.kubernetes.io/is-default-class"], "true")
        self.assertEqual(sc["provisioner"], "ebs.csi.aws.com")
        self.assertEqual(sc["parameters"], {"type": "gp3", "encrypted": "true"})


class TestAwsOverlays(unittest.TestCase):
    PROFILES = {"dev": ("sizes/small", "postgres"), "staging": ("sizes/medium", "zone-spread")}

    def render(self, env):
        return [d for d in yaml.safe_load_all(render_overlay.render(deployments.aws(env, self.PROFILES[env]))) if d]

    def check(self, env, replicas):
        docs = self.render(env)
        deployments = [d for d in docs if d["kind"] == "Deployment"]
        self.assertEqual(len(deployments), 3)
        for d in deployments:
            self.assertEqual(d["spec"]["replicas"], replicas)
            image = d["spec"]["template"]["spec"]["containers"][0]["image"]
            self.assertIn(f"/acme-{env}/", image)
        keys = [i["remoteRef"]["key"] for d in docs if d["kind"] == "ExternalSecret" for i in d["spec"]["data"]]
        self.assertTrue(keys and all(k.startswith(f"acme/{env}/") for k in keys), keys)
        return docs, deployments

    def test_tls_listener_and_certificate_come_from_secrets_manager(self):
        for env in self.PROFILES:
            docs = self.render(env)
            gateway = next(d for d in docs if d["kind"] == "Gateway")
            tls = [s for s in gateway["spec"]["servers"] if s["port"]["number"] == 443]
            self.assertEqual(len(tls), 1, env)
            self.assertEqual(tls[0]["tls"], {"mode": "SIMPLE", "credentialName": "gateway-tls", "minProtocolVersion": "TLSV1_2"})
            secret = next(d for d in docs if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "gateway-tls")
            self.assertEqual(secret["metadata"]["namespace"], "istio-system")
            self.assertEqual(secret["spec"]["target"]["template"]["type"], "kubernetes.io/tls")
            self.assertEqual({i["remoteRef"]["key"] for i in secret["spec"]["data"]}, {f"acme/{env}/gateway-tls"})

    def test_dev_overlay(self):
        self.check("dev", 1)

    def test_staging_overlay(self):
        docs, deployments = self.check("staging", 2)
        self.assertEqual(len([d for d in docs if d["kind"] == "PodDisruptionBudget"]), 3)
        for d in deployments:
            spread = d["spec"]["template"]["spec"]["topologySpreadConstraints"]
            self.assertEqual(spread[0]["topologyKey"], "topology.kubernetes.io/zone")
            self.assertEqual(spread[0]["labelSelector"]["matchLabels"], d["spec"]["selector"]["matchLabels"])


class TestPreDestroy(unittest.TestCase):
    def run_script(self, context):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        log = Path(tmp) / "calls.log"
        shims = {
            "kubectl": f'#!/usr/bin/env bash\necho "kubectl $*" >>"{log}"\n[[ "$1 $2" == "config current-context" ]] && echo "{context}"\nexit 0\n',
            "aws": f'#!/usr/bin/env bash\necho "aws $*" >>"{log}"\n[[ "$*" == *describe-load-balancers* ]] && echo 0\nexit 0\n',
        }
        for name, body in shims.items():
            path = Path(tmp) / name
            path.write_text(body)
            path.chmod(0o755)
        proc = deployments.run(DEPLOYMENT, tmp, "pre_destroy_aws.sh", ENV="dev", PATH=f"{tmp}:{os.environ['PATH']}")
        return proc, log.read_text() if log.exists() else ""

    def test_deletes_argocd_apps_before_gateway_then_waits_for_nlb(self):
        proc, calls = self.run_script("arn:aws:eks:us-east-2:111122223333:cluster/acme-dev")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertLess(calls.index("delete application"), calls.index("delete svc istio-gateway"))
        self.assertLess(calls.index("delete svc istio-gateway"), calls.index("describe-load-balancers"))
        pvc = [c for c in calls.splitlines() if "delete pvc" in c]
        self.assertEqual(len(pvc), 2)
        self.assertTrue(all("-n cloud-boot-app" in c or "-n openbao" in c for c in pvc), pvc)

    def test_refuses_wrong_cluster(self):
        proc, calls = self.run_script("gke_other_us-central1_acme-staging-gke")
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotIn("delete", calls)


if __name__ == "__main__":
    unittest.main()
