from pathlib import Path
import subprocess
import yaml

MCI_ROOT = Path(__file__).resolve().parents[1]


def _load_yaml(rel: str):
    return yaml.safe_load((MCI_ROOT / rel).read_text(encoding="utf-8"))


def test_trivy_operator_pinned_and_local_safe():
    base = _load_yaml("gitops-platform/values.yaml")["apps"]["trivy-operator"]
    assert base["enabled"] is True
    assert base["namespace"] == "trivy-system"
    assert base["chart"] == "trivy-operator"
    assert base["repoVersion"] == "0.38.1"

    vo = base["valuesObject"]
    assert vo["operator"]["scanJobsConcurrentLimit"] == 1
    assert vo["nodeCollector"]["enabled"] is False
    assert vo["trivy"]["command"] == "image"
    assert vo["trivy"]["image"]["tag"] == "0.76.2"
    assert vo["trivy"]["ignoreUnfixed"] is True
    assert vo["trivy"]["severity"] == "HIGH,CRITICAL"
    assert vo["trivy"]["insecureRegistries"]["local"] == "localhost:5000"

    sc = vo["trivyOperator"]["scanJobPodTemplateContainerSecurityContext"]
    assert sc["runAsNonRoot"] is True
    assert sc["allowPrivilegeEscalation"] is False
    assert sc["readOnlyRootFilesystem"] is True
    assert sc["capabilities"]["drop"] == ["ALL"]
    assert sc["seccompProfile"]["type"] == "RuntimeDefault"


def test_trivy_operator_gke_autopilot_compatible():
    gcp = _load_yaml("gitops-platform/values-gcp.yaml")["apps"]["trivy-operator"]
    assert gcp["enabled"] is True
    vo = gcp["valuesObject"]
    assert vo["nodeCollector"]["enabled"] is False
    assert vo["trivy"]["command"] == "image"
    assert vo["trivy"]["insecureRegistries"] == {}
    assert vo["trivyOperator"]["scanJobAutomountServiceAccountToken"] is True
    assert vo["trivy"]["resources"]["requests"]["cpu"] == "250m"
    assert vo["trivy"]["resources"]["requests"]["memory"] == "512Mi"


def test_trivy_operator_aws_irsa_and_render_script():
    aws = _load_yaml("gitops-platform/values-aws.yaml")["apps"]["trivy-operator"]
    vo = aws["valuesObject"]
    assert vo["trivy"]["command"] == "image"
    assert vo["trivy"]["insecureRegistries"] == {}
    assert vo["trivyOperator"]["scanJobAutomountServiceAccountToken"] is True

    irsa_tf = (MCI_ROOT / "modules" / "aws" / "irsa_roles.tf").read_text(encoding="utf-8")
    assert 'module "irsa_trivy_operator"' in irsa_tf
    for action in (
        "ecr:GetAuthorizationToken",
        "ecr:BatchCheckLayerAvailability",
        "ecr:GetDownloadUrlForLayer",
        "ecr:BatchGetImage",
    ):
        assert action in irsa_tf

    gcp_wi = (MCI_ROOT / "modules" / "gcp" / "workload_roles.tf").read_text(encoding="utf-8")
    assert 'module "wi_trivy_operator"' in gcp_wi
    assert "roles/artifactregistry.reader" in gcp_wi

    env = {
        "CLUSTER_NAME": "c",
        "AWS_REGION": "us-east-2",
        "VPC_ID": "vpc-1",
        "LBC_ROLE_ARN": "arn:aws:iam::1:role/lbc",
        "ESO_ROLE_ARN": "arn:aws:iam::1:role/eso",
        "ALLOWED_CIDR": "1.2.3.4/32",
        "OPENBAO_ROLE_ARN": "arn:aws:iam::1:role/bao",
        "OPENBAO_KMS_KEY_ID": "kms-1",
        "FLUENTBIT_ROLE_ARN": "arn:aws:iam::1:role/fb",
        "TRIVY_ROLE_ARN": "arn:aws:iam::1:role/trivy",
    }
    res = subprocess.run(
        ["bash", str(MCI_ROOT / "bin" / "render_aws_values.sh")],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    rendered = yaml.safe_load(res.stdout)
    ann = rendered["apps"]["trivy-operator"]["valuesObject"]["serviceAccount"]["annotations"]
    assert ann["eks.amazonaws.com/role-arn"] == "arn:aws:iam::1:role/trivy"


def test_trivy_ci_workflow_and_ignore_file():
    assert (MCI_ROOT / ".trivyignore.yaml").is_file()
    wf = (MCI_ROOT / ".github" / "workflows" / "trivy-security.yml").read_text(encoding="utf-8")
    assert 'TRIVY_VERSION: "0.76.2"' in wf
    assert "--ignore-unfixed" in wf
    assert "--severity HIGH,CRITICAL" in wf
    assert "--format sarif" in wf
    assert "--format cyclonedx" in wf
    assert "trivy config" in wf
    assert "trivy fs" in wf
    assert "trivy image" in wf
