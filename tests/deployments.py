"""Deployment outputs for tests, in the shape workspaces/<cloud> reports them. "acme" is on purpose not the project's
real name: a name written into a script or manifest then shows up as a failure."""

import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bin"))
SERVICES = ["edge-gateway", "cloud-boot-app", "audit-service"]


def aws(environment="dev", components=("sizes/small",)):
    name = f"acme-{environment}"
    role = f"arn:aws:iam::111122223333:role/{name}"
    return {
        "cloud": "aws", "account_id": "111122223333", "project_name": "acme", "environment": environment,
        "region": "eu-west-1", "cluster_name": name, "vpc_id": "vpc-0abc",
        "registry": f"111122223333.dkr.ecr.eu-west-1.amazonaws.com/{name}", "store_prefix": f"acme/{environment}",
        "openbao_init_secret": f"acme-ops/{environment}/openbao-init", "openbao_kms_key_id": "1111-bao-key",
        "log_group": f"/aws/eks/{name}/application",
        "database_host": f"{name}-cloud-boot-app.abc.eu-west-1.rds.amazonaws.com", "database_cidr": "10.10.0.0/16",
        "database_instance": f"{name}-cloud-boot-app", "aws_lb_controller_role_arn": f"{role}-lbc",
        "external_secrets_role_arn": f"{role}-eso", "fluent_bit_role_arn": f"{role}-fb",
        "openbao_role_arn": f"{role}-bao", "trivy_operator_role_arn": f"{role}-trivy",
        "services": SERVICES, "image_tag": "v9.9.9", "app_components": list(components),
        "platform_values_files": ["values-aws.yaml"], "gateway_host": "",
    }


def gcp(environment="dev", components=("sizes/small",)):
    name = f"acme-{environment}"
    return {
        "cloud": "gcp", "project_id": "acme-project", "project_name": "acme", "environment": environment,
        "region": "europe-west1", "cluster_name": f"{name}-gke", "network_name": f"{name}-vpc",
        "registry": f"europe-west1-docker.pkg.dev/acme-project/{name}-apps", "store_prefix": name,
        "trust_domain": "acme-project.svc.id.goog",
        "database_host": "10.90.0.3", "database_cidr": "10.90.0.3/32", "database_instance": f"{name}-cloud-boot-app-abc123",
        "external_secrets_email": f"{name}-eso-wi@acme-project.iam.gserviceaccount.com",
        "services": SERVICES, "image_tag": "v9.9.9", "app_components": list(components),
        "platform_values_files": ["values-gcp.yaml"], "gateway_host": name,
    }


def run(values, folder, *command, **env):
    """Run a script from bin/ against these values instead of a Terraform state."""
    source = Path(folder) / "deployment.json"
    source.write_text(json.dumps(values))
    inherited = {k: v for k, v in os.environ.items() if k not in ("ENV", "GATEWAY_HOST")}
    return subprocess.run([str(ROOT / "bin" / command[0]), *command[1:]], capture_output=True, text=True,
                          env={**inherited, "DEPLOYMENT_FILE": str(source), **env})
