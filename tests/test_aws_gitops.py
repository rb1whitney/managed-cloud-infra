"""Offline checks for the AWS GitOps profiles and teardown script (no cluster, no AWS)."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
GITOPS = ROOT / "gitops-platform"
PARITY = {"crossplane", "gatekeeper", "openbao", "alloy", "prometheus", "jaeger", "grafana", "kiali"}
RUNTIME_ENV = {
    "CLUSTER_NAME": "three-service-mesh-dev",
    "AWS_REGION": "us-east-2",
    "VPC_ID": "vpc-0abc",
    "LBC_ROLE_ARN": "arn:aws:iam::111122223333:role/lbc",
    "ESO_ROLE_ARN": "arn:aws:iam::111122223333:role/eso",
    "ALLOWED_CIDR": "203.0.113.10/32",
    "OPENBAO_ROLE_ARN": "arn:aws:iam::111122223333:role/bao",
    "OPENBAO_KMS_KEY_ID": "1111-bao-key",
    "FLUENTBIT_ROLE_ARN": "arn:aws:iam::111122223333:role/fb",
}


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
        self.runtime.write_text(subprocess.run(
            [str(ROOT / "bin/render_aws_values.sh")],
            env={**os.environ, **RUNTIME_ENV}, check=True, capture_output=True, text=True,
        ).stdout)
        self.base = GITOPS / "values.yaml"
        self.aws = GITOPS / "values-aws.yaml"

    def test_dev_profile(self):
        apps = render_apps(self.base, self.aws, self.runtime)
        self.assertEqual(PARITY - set(apps), set(), "addons installed on GCP dev must be installed here")
        bao = apps["openbao"]["server"]
        self.assertEqual(bao["ha"]["replicas"], 1)
        self.assertEqual(bao["dataStorage"]["storageClass"], "gp3")
        self.assertEqual(bao["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"], RUNTIME_ENV["OPENBAO_ROLE_ARN"])
        config = bao["ha"]["raft"]["config"]
        for fragment in ('storage "raft"', 'seal "awskms"', 'kms_key_id = "1111-bao-key"', 'region     = "us-east-2"'):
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
        self.assertEqual(lbc["clusterName"], "three-service-mesh-dev")
        self.assertEqual(lbc["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"], RUNTIME_ENV["LBC_ROLE_ARN"])
        self.assertEqual(
            apps["external-secrets"]["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"],
            RUNTIME_ENV["ESO_ROLE_ARN"],
        )

    def test_log_shipping_drops_probes_and_collects_kernel_oom(self):
        fb = render_apps(self.base, self.aws, self.runtime)["aws-for-fluent-bit"]
        self.assertEqual(fb["cloudWatchLogs"]["logGroupName"], "/aws/eks/three-service-mesh-dev/application")
        self.assertFalse(fb["cloudWatchLogs"]["autoCreateGroup"], "Terraform owns the group so it expires")
        self.assertEqual(fb["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"], RUNTIME_ENV["FLUENTBIT_ROLE_ARN"])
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
        env = {**os.environ, **RUNTIME_ENV}
        env.pop("ALLOWED_CIDR")
        proc = subprocess.run([str(ROOT / "bin/render_aws_values.sh")], env=env, capture_output=True, text=True)
        self.assertNotEqual(proc.returncode, 0)


class TestStorageClass(unittest.TestCase):
    def test_gp3_is_the_default_and_encrypted(self):
        sc = yaml.safe_load((GITOPS / "aws-cluster/storageclass.yaml").read_text())
        self.assertEqual(sc["metadata"]["name"], "gp3")
        self.assertEqual(sc["metadata"]["annotations"]["storageclass.kubernetes.io/is-default-class"], "true")
        self.assertEqual(sc["provisioner"], "ebs.csi.aws.com")
        self.assertEqual(sc["parameters"], {"type": "gp3", "encrypted": "true"})


class TestAwsOverlays(unittest.TestCase):
    def check(self, overlay, env, replicas):
        docs = kustomize(overlay)
        deployments = [d for d in docs if d["kind"] == "Deployment"]
        self.assertEqual(len(deployments), 3)
        for d in deployments:
            self.assertEqual(d["spec"]["replicas"], replicas)
            image = d["spec"]["template"]["spec"]["containers"][0]["image"]
            self.assertIn(f"/three-service-mesh-{env}/", image)
        keys = [i["remoteRef"]["key"] for d in docs if d["kind"] == "ExternalSecret" for i in d["spec"]["data"]]
        self.assertTrue(keys and all(k.startswith(f"three-service-mesh/{env}/") for k in keys), keys)
        return docs, deployments

    def test_tls_listener_and_certificate_come_from_secrets_manager(self):
        for overlay, env in (("aws", "dev"), ("aws-staging", "staging")):
            docs = kustomize(overlay)
            gateway = next(d for d in docs if d["kind"] == "Gateway")
            tls = [s for s in gateway["spec"]["servers"] if s["port"]["number"] == 443]
            self.assertEqual(len(tls), 1, overlay)
            self.assertEqual(tls[0]["tls"], {"mode": "SIMPLE", "credentialName": "gateway-tls", "minProtocolVersion": "TLSV1_2"})
            secret = next(d for d in docs if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "gateway-tls")
            self.assertEqual(secret["metadata"]["namespace"], "istio-system")
            self.assertEqual(secret["spec"]["target"]["template"]["type"], "kubernetes.io/tls")
            self.assertEqual({i["remoteRef"]["key"] for i in secret["spec"]["data"]}, {f"three-service-mesh/{env}/gateway-tls"})

    def test_dev_overlay(self):
        self.check("aws", "dev", 1)

    def test_staging_overlay(self):
        docs, deployments = self.check("aws-staging", "staging", 2)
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
        env = {**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}", "CLUSTER_NAME": "three-service-mesh-dev",
               "VPC_ID": "vpc-0abc", "AWS_REGION": "us-east-2"}
        proc = subprocess.run([str(ROOT / "bin/pre_destroy_aws.sh")], env=env, capture_output=True, text=True)
        return proc, log.read_text() if log.exists() else ""

    def test_deletes_argocd_apps_before_gateway_then_waits_for_nlb(self):
        proc, calls = self.run_script("arn:aws:eks:us-east-2:111122223333:cluster/three-service-mesh-dev")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertLess(calls.index("delete application"), calls.index("delete svc istio-gateway"))
        self.assertLess(calls.index("delete svc istio-gateway"), calls.index("describe-load-balancers"))
        pvc = [c for c in calls.splitlines() if "delete pvc" in c]
        self.assertEqual(len(pvc), 2)
        self.assertTrue(all("-n cloud-boot-app" in c or "-n openbao" in c for c in pvc), pvc)

    def test_refuses_wrong_cluster(self):
        proc, calls = self.run_script("gke_other_us-central1_three-service-mesh-staging-gke")
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotIn("delete", calls)


if __name__ == "__main__":
    unittest.main()
