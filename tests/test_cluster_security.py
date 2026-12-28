import re
from pathlib import Path
import yaml

MCI_ROOT = Path(__file__).resolve().parents[1]


def _load_docs(path: Path):
    return [doc for doc in yaml.safe_load_all(path.read_text(encoding="utf-8")) if doc]


def test_aws_eks_security_hardening():
    aws_main = (MCI_ROOT / "modules" / "aws" / "main.tf").read_text(encoding="utf-8")
    assert 'authentication_mode = "API"' in aws_main
    assert "API_AND_CONFIG_MAP" not in aws_main
    assert "service_account_role_arn = module.irsa_vpc_cni.role_arn" in aws_main
    assert 'enableNetworkPolicy = "true"' in aws_main
    assert ':aud" = "sts.amazonaws.com"' in aws_main

    irsa_roles = (MCI_ROOT / "modules" / "aws" / "irsa_roles.tf").read_text(encoding="utf-8")
    assert 'module "irsa_vpc_cni"' in irsa_roles
    assert "AmazonEKS_CNI_Policy" in irsa_roles

    aws_sec = (MCI_ROOT / "workspaces" / "aws-bootstrap" / "account_security.tf").read_text(encoding="utf-8")
    assert 'resource "aws_guardduty_detector" "main"' in aws_sec
    assert 'name        = "EKS_RUNTIME_MONITORING"' in aws_sec
    assert 'name        = "EKS_AUDIT_LOGS"' in aws_sec

    # One per account, so no environment switches it on by itself any more: the go-live checklist has to
    checklist = (MCI_ROOT / "docs" / "cross_cloud.md").read_text(encoding="utf-8").split("## Before going live")[1]
    assert "enable_guardduty_eks_runtime" in checklist


def test_gcp_gke_private_endpoint_configurable():
    gcp_main = (MCI_ROOT / "modules" / "gcp" / "main.tf").read_text(encoding="utf-8")
    assert "enable_private_endpoint = var.enable_private_endpoint" in gcp_main
    assert "enable_private_endpoint = false" not in gcp_main

    gcp_vars = (MCI_ROOT / "modules" / "gcp" / "variables.tf").read_text(encoding="utf-8")
    assert 'variable "enable_private_endpoint"' in gcp_vars

    ws_main = (MCI_ROOT / "workspaces" / "gcp" / "main.tf").read_text(encoding="utf-8")
    assert re.search(r"^\s*enable_private_endpoint\s*=\s*var\.enable_private_endpoint$", ws_main, re.MULTILINE)

    prod_tfvars = MCI_ROOT / "workspaces" / "gcp" / "envs" / "prod.tfvars"
    if prod_tfvars.is_file():
        assert "enable_private_endpoint = true" in prod_tfvars.read_text(encoding="utf-8")


def test_namespace_enforces_restricted_pod_security():
    ns_docs = _load_docs(
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "namespace.yaml"
    )
    labels = ns_docs[0]["metadata"]["labels"]
    assert labels["pod-security.kubernetes.io/enforce"] == "restricted"
    assert labels["pod-security.kubernetes.io/audit"] == "restricted"
    assert labels["pod-security.kubernetes.io/warn"] == "restricted"


def test_l3_l4_network_policies_default_deny_and_db_isolation():
    netpol_path = (
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "network-policies.yaml"
    )
    docs = _load_docs(netpol_path)
    by_name = {d["metadata"]["name"]: d for d in docs if d.get("kind") == "NetworkPolicy"}

    assert "default-deny-all" in by_name
    assert set(by_name["default-deny-all"]["spec"]["policyTypes"]) == {"Ingress", "Egress"}
    assert by_name["default-deny-all"]["spec"]["podSelector"] == {}

    assert "postgres-netpol" in by_name
    pg_ingress = by_name["postgres-netpol"]["spec"]["ingress"]
    assert len(pg_ingress) == 1
    assert pg_ingress[0]["from"] == [{"podSelector": {"matchLabels": {"app": "cloud-boot-app"}}}]
    assert pg_ingress[0]["ports"] == [{"protocol": "TCP", "port": 5432}]

    kustomization = (
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "kustomization.yaml"
    ).read_text(encoding="utf-8")
    assert "network-policies.yaml" in kustomization


def test_workloads_disable_service_account_token_automount():
    workload_files = [
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "edge-gateway.yaml",
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "cloud-boot-app.yaml",
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "audit-service.yaml",
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "components" / "postgres" / "postgres.yaml",
    ]
    for path in workload_files:
        for doc in _load_docs(path):
            kind = doc.get("kind")
            if kind == "ServiceAccount":
                assert doc.get("automountServiceAccountToken") is False, f"{path} SA must disable token automount"
            elif kind in ("Deployment", "StatefulSet"):
                pod_spec = doc["spec"]["template"]["spec"]
                assert pod_spec.get("automountServiceAccountToken") is False, f"{path} {kind} must disable token automount"


def test_gatekeeper_disallows_latest_image_tag():
    docs = _load_docs(MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "addons" / "gatekeeper-policy.yaml")
    kinds = {(d["kind"], d["metadata"]["name"]) for d in docs}
    assert ("ConstraintTemplate", "k8sdisallowlatesttag") in kinds
    assert ("K8sDisallowLatestTag", "disallow-latest-tag") in kinds
    constraint = next(d for d in docs if d["kind"] == "K8sDisallowLatestTag")
    assert constraint["spec"]["enforcementAction"] == "deny"
