import re
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover - fallback when pytest lacks PyYAML
    yaml = None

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

    base_kustomization = (
        MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "base" / "three-service-mesh" / "kustomization.yaml"
    )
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


def test_temporal_workload_toggles_default_false_and_annotated():
    toggles = (
        "enable_temporal_cloudsql",
        "enable_temporal_artifacts_bucket",
        "enable_temporal_binauthz_allowlist",
        "enable_temporal_observability",
    )

    # 1. All 4 Terraform toggle variables exist in all 3 layers with type=bool, default=false.
    for layer in ("modules", "compositions", "workspaces"):
        vars_path = MCI_ROOT / layer / "gcp" / "variables.tf"
        text = vars_path.read_text(encoding="utf-8")
        for toggle in toggles:
            match = re.search(
                rf'variable\s+"{re.escape(toggle)}"\s*\{{(.*?)\n\}}',
                text,
                re.DOTALL,
            )
            assert match, f"Missing variable {toggle} in {vars_path}"
            block = match.group(1)
            assert re.search(r"type\s*=\s*bool\b", block), f"{toggle} must be bool in {vars_path}"
            assert re.search(r"default\s*=\s*false\b", block), f"{toggle} must default to false in {vars_path}"

    # 2. modules/gcp/temporal.tf exists and gates every resource/module with count = var.enable_temporal_* ? 1 : 0.
    temporal_tf = MCI_ROOT / "modules" / "gcp" / "temporal.tf"
    assert temporal_tf.is_file(), f"Missing {temporal_tf}"
    temporal_text = temporal_tf.read_text(encoding="utf-8")
    blocks = list(
        re.finditer(
            r"^(resource|module)\s+[^\n]+\{\n(.*?)(?=^(?:resource|module)\s|\Z)",
            temporal_text,
            re.MULTILINE | re.DOTALL,
        )
    )
    assert blocks, f"No resource/module blocks found in {temporal_tf}"
    gate_pattern = re.compile(r"count\s*=\s*var\.enable_temporal_[a-z_]+(\s*\|\|\s*var\.enable_cross_cloud)?\s*\?\s*1\s*:\s*0")
    for block in blocks:
        header = block.group(0).splitlines()[0]
        assert gate_pattern.search(block.group(2)), f"Ungated block in {temporal_tf}: {header}"

    # 3. workspaces/gcp/envs/dev.tfvars sets all 4 toggles to false and annotates each for AI Temporal workloads.
    dev_tfvars = MCI_ROOT / "workspaces" / "gcp" / "envs" / "dev.tfvars"
    tfvars_lines = dev_tfvars.read_text(encoding="utf-8").splitlines()
    for toggle in toggles:
        idx = next(
            (i for i, line in enumerate(tfvars_lines) if re.match(rf"^{re.escape(toggle)}\s*=\s*false\b", line)),
            None,
        )
        assert idx is not None, f"{toggle} = false missing in {dev_tfvars}"
        comment_window = "\n".join(tfvars_lines[max(0, idx - 3) : idx]).lower()
        assert "temporal" in comment_window and "required for testing ai temporal workloads" in comment_window, (
            f"Missing AI Temporal workload annotation comment before {toggle} in {dev_tfvars}"
        )

    # 4. GitOps/Helm values files parse cleanly, default all 3 apps to enabled: false, and annotate them.
    for values_name in ("values.yaml", "values-gcp.yaml", "values-gcp-staging.yaml"):
        values_path = MCI_ROOT / "gitops-platform" / values_name
        raw = values_path.read_text(encoding="utf-8")
        data = yaml.safe_load(raw) if yaml is not None else None
        for app_name in ("temporal", "temporal-monitoring", "temporal-fleet"):
            if data is not None:
                apps = data["apps"]
                assert app_name in apps, f"Missing apps.{app_name} in {values_path}"
                assert apps[app_name]["enabled"] is False, f"apps.{app_name}.enabled must be false in {values_path}"
            app_match = re.search(rf"^  {re.escape(app_name)}:\s*$", raw, re.MULTILINE)
            assert app_match, f"Could not locate apps.{app_name} block in {values_path}"
            after_lines = raw[app_match.end() :].splitlines()
            enabled_line = next((line for line in after_lines if line.strip()), "")
            assert re.match(r"^\s{4}enabled:\s*false\s*$", enabled_line), (
                f"apps.{app_name}.enabled must be false in {values_path}, got: {enabled_line!r}"
            )
            prefix_lines = raw[: app_match.start()].splitlines()[-4:]
            prefix = "\n".join(prefix_lines).lower()
            assert "required for testing ai temporal workloads" in prefix, (
                f"Missing AI Temporal workload annotation above apps.{app_name} in {values_path}"
            )

    # 5. Addon kustomization and PodMonitoring manifests exist and reference monitoring.googleapis.com/v1 PodMonitoring.
    addon_dir = MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "addons" / "temporal-monitoring"
    kustomization_path = addon_dir / "kustomization.yaml"
    pod_monitoring_path = addon_dir / "pod-monitoring.yaml"
    assert kustomization_path.is_file(), f"Missing {kustomization_path}"
    assert pod_monitoring_path.is_file(), f"Missing {pod_monitoring_path}"

    kustomization_raw = kustomization_path.read_text(encoding="utf-8")
    pm_raw = pod_monitoring_path.read_text(encoding="utf-8")
    if yaml is not None:
        kustomization = yaml.safe_load(kustomization_raw)
        assert "pod-monitoring.yaml" in kustomization.get("resources", [])
        pm_docs = [d for d in yaml.safe_load_all(pm_raw) if d]
        assert len(pm_docs) >= 2, f"Expected >=2 PodMonitoring docs in {pod_monitoring_path}"
        for doc in pm_docs:
            assert doc.get("apiVersion") == "monitoring.googleapis.com/v1"
            assert doc.get("kind") == "PodMonitoring"
    else:
        assert "pod-monitoring.yaml" in kustomization_raw
        assert len(re.findall(r"^apiVersion:\s*monitoring\.googleapis\.com/v1\s*$", pm_raw, re.MULTILINE)) >= 2
        assert len(re.findall(r"^kind:\s*PodMonitoring\s*$", pm_raw, re.MULTILINE)) >= 2

    # 6. Ephemeral temporal-fleet manifests exist and dashboard queries live Temporal 0.72.0 metric name.
    fleet_dir = MCI_ROOT / "gitops-platform" / "fleet" / "apps" / "temporal-fleet"
    for manifest in (
        "kustomization.yaml",
        "namespace.yaml",
        "network-policy.yaml",
        "worker-deployment.yaml",
        "omes-stress-job.yaml",
    ):
        assert (fleet_dir / manifest).is_file(), f"Missing {fleet_dir / manifest}"

    fleet_kustomization_raw = (fleet_dir / "kustomization.yaml").read_text(encoding="utf-8")
    assert "namespace.yaml" in fleet_kustomization_raw
    assert "network-policy.yaml" in fleet_kustomization_raw

    assert "matchExpressions:" in pm_raw and "app.kubernetes.io/component" in pm_raw, (
        f"Expected narrowed matchExpressions selector in {pod_monitoring_path}"
    )

    policy_tf = MCI_ROOT / "workspaces" / "gcp-bootstrap" / "image_policy.tf"
    assert re.search(r'evaluation_mode\s*=\s*"ALWAYS_DENY"', policy_tf.read_text(encoding="utf-8")), (
        f"BinAuthz must enforce ALWAYS_DENY in {policy_tf}"
    )
    assert re.search(r'ssl_mode\s*=\s*"ENCRYPTED_ONLY"', temporal_text), (
        f"Cloud SQL must enforce ENCRYPTED_ONLY ssl_mode in {temporal_tf}"
    )
    assert re.search(r"disk_autoresize_limit\s*=\s*50\b", temporal_text), (
        f"Cloud SQL must cap disk_autoresize_limit in {temporal_tf}"
    )

    vpc_tf = MCI_ROOT / "modules" / "gcp" / "vpc.tf"
    vpc_text = vpc_tf.read_text(encoding="utf-8")
    assert re.search(r'filter\s*=\s*"ERRORS_ONLY"', vpc_text), (
        f"Cloud NAT log_config must use ERRORS_ONLY in {vpc_tf}"
    )

    assert "prometheus.googleapis.com/service_requests/counter" in temporal_text, (
        f"Missing live service_requests metric filter in {temporal_tf}"
    )
    assert "prometheus.googleapis.com/temporal_service_requests/counter" not in temporal_text, (
        f"Stale temporal_service_requests metric filter still present in {temporal_tf}"
    )
