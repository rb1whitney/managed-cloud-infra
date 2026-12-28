#!/usr/bin/env bash
set -euo pipefail

# Codifies Step 4: Full GCP teardown (LB/STS/PVC cleanup, workspaces/gcp destroy,
# orphaned gke-csm-* firewall cleanup, and optional --full bootstrap/bucket purge).
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
GCP_PROJECT_ID="${GCP_PROJECT_ID:?Set GCP_PROJECT_ID}"
DEPLOYER_SA="${DEPLOYER_SA:?Set DEPLOYER_SA}"
ENV_NAME="${1:-dev}"
FULL_MODE="${2:-}"
STATE_BUCKET="${STATE_BUCKET:-${GCP_PROJECT_ID}-tfstate}"
GCP_DIR="${ROOT_DIR}/workspaces/gcp"
BOOTSTRAP_DIR="${ROOT_DIR}/workspaces/gcp-bootstrap"

export KUBECONFIG="${KUBECONFIG:-${HOME}/.kube/gke-${ENV_NAME}.yaml}"
if [[ -f "$KUBECONFIG" ]]; then
  "${ROOT_DIR}/bin/pre_destroy_gcp.sh" || true
fi

MY_IP="${MY_IP:-$(curl -s --max-time 5 https://ifconfig.me || echo "10.0.0.0")}"
[[ "$MY_IP" == */* ]] || MY_IP="${MY_IP}/32"

TF_VARS=(
  -var-file="../../config/project.tfvars"
  -var-file="envs/${ENV_NAME}.tfvars"
  -var="gcp_project_id=${GCP_PROJECT_ID}"
  -var="impersonate_service_account=${DEPLOYER_SA}"
  -var="master_authorized_cidrs=[{cidr_block=\"${MY_IP}\",display_name=\"workstation\"}]"
)

terraform -chdir="$GCP_DIR" init -input=false -reconfigure \
  -backend-config="bucket=${STATE_BUCKET}" \
  -backend-config="prefix=workspaces/gcp-${ENV_NAME}" \
  -backend-config="impersonate_service_account=${DEPLOYER_SA}"

# Read before the destroy, which removes the output
NETWORK_NAME="$(ENV="$ENV_NAME" python3 "${ROOT_DIR}/bin/deployment.py" gcp network_name)"

terraform -chdir="$GCP_DIR" plan -destroy -input=false "${TF_VARS[@]}" -out=tfplan-destroy
if ! terraform -chdir="$GCP_DIR" apply -input=false tfplan-destroy; then
  echo "Cleaning orphaned gke-csm-* firewall rules blocking VPC deletion..."
  for fw in $(gcloud compute firewall-rules list --project "$GCP_PROJECT_ID" \
    --filter="network~${NETWORK_NAME}" --format="value(name)"); do
    gcloud compute firewall-rules delete "$fw" --project "$GCP_PROJECT_ID" --quiet
  done
  terraform -chdir="$GCP_DIR" plan -destroy -input=false "${TF_VARS[@]}" -out=tfplan-destroy
  terraform -chdir="$GCP_DIR" apply -input=false tfplan-destroy
fi
rm -f "${GCP_DIR}/tfplan-destroy"

if [[ "$FULL_MODE" == "--full" ]]; then
  BILLING_ID="${BILLING_ACCOUNT_ID:?Set BILLING_ACCOUNT_ID for --full teardown}"
  DEV_EMAIL="${DEVELOPER_USER_EMAIL:?Set DEVELOPER_USER_EMAIL for --full teardown}"
  gcloud storage rm --recursive --all-versions "gs://${STATE_BUCKET}" || true
  USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT="$GCP_PROJECT_ID" \
    terraform -chdir="$BOOTSTRAP_DIR" plan -destroy -input=false \
      -var-file="../../config/project.tfvars" \
      -var="billing_account_id=${BILLING_ID}" \
      -var="developer_user_email=${DEV_EMAIL}" \
      -out=tfplan-destroy
  USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT="$GCP_PROJECT_ID" \
    terraform -chdir="$BOOTSTRAP_DIR" apply -input=false tfplan-destroy
  rm -f "${BOOTSTRAP_DIR}/tfplan-destroy"
fi
