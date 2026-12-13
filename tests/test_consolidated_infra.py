from pathlib import Path

MCI_ROOT = Path(__file__).resolve().parents[1]


def test_zero_trust_boundary_rules_migrated():
    boundary_tf = MCI_ROOT / "modules" / "common" / "boundary_rules" / "main.tf"
    assert boundary_tf.is_file(), "Missing boundary_rules module from multi-cloud-container"
    text = boundary_tf.read_text(encoding="utf-8")
    assert 'resource "aws_security_group" "tgw_boundary"' in text
    assert 'resource "google_compute_firewall" "hub_boundary"' in text


def test_karpenter_and_gke_fleet_nap_migrated():
    aws_karpenter = MCI_ROOT / "modules" / "aws" / "karpenter.tf"
    gcp_fleet = MCI_ROOT / "modules" / "gcp" / "fleet.tf"
    assert aws_karpenter.is_file(), "Missing AWS Karpenter / EKS Blueprints addon configuration"
    assert gcp_fleet.is_file(), "Missing GCP GKE Hub Fleet & ConfigManagement configuration"
    assert "enable_karpenter" in aws_karpenter.read_text(encoding="utf-8")
    gcp_text = gcp_fleet.read_text(encoding="utf-8")
    assert "google_gke_hub_membership" in gcp_text
    assert "google_gke_hub_feature_membership" in gcp_text


def test_env_tfvars_and_gitops_fleet_migrated():
    for cloud in ("aws", "gcp"):
        for env in ("dev", "prod"):
            tfv = MCI_ROOT / "workspaces" / cloud / "envs" / f"{env}.tfvars"
            assert tfv.is_file(), f"Missing {tfv}"

    base_kustomization = MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "kustomization.yaml"
    assert base_kustomization.is_file(), f"Missing {base_kustomization}"
    for overlay in ("aws", "aws-staging", "gcp", "gcp-staging", "local"):
        overlay_k = MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "overlays" / overlay / "kustomization.yaml"
        assert overlay_k.is_file(), f"Missing {overlay_k}"


def test_aws_eks_platform_modules_present():
    aws_dir = MCI_ROOT / "modules" / "aws"
    for tf_file in ("main.tf", "vpc.tf", "node_groups.tf", "irsa_roles.tf", "openbao.tf", "telemetry.tf"):
        assert (aws_dir / tf_file).is_file(), f"Missing {aws_dir / tf_file}"
    assert not (aws_dir / "bedrock-kb").exists(), "Legacy bedrock-kb module should remain removed"


def test_cluster_forge_bootstrap_flags_and_kyverno_docs_migrated():
    bootstrap = (MCI_ROOT / "bin" / "bootstrap.sh").read_text(encoding="utf-8")
    assert "--cluster-size=" in bootstrap
    assert "--apps=" in bootstrap
    assert "--disabled-apps=" in bootstrap
    assert (MCI_ROOT / "docs" / "kyverno_modular_design.md").is_file()
