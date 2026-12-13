#!/usr/bin/env bash
set -euo pipefail

# Codifies Step 2a: GCS backend init, workspaces/gcp plan/apply (dev or staging),
# fresh Artifact Registry login, and :v0.1.0 image build/push.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
GCP_PROJECT_ID="${GCP_PROJECT_ID:?Set GCP_PROJECT_ID}"
DEPLOYER_SA="${DEPLOYER_SA:?Set DEPLOYER_SA}"
STATE_BUCKET="${STATE_BUCKET:-${GCP_PROJECT_ID}-tfstate}"
ENV_NAME="${1:-dev}"
NOTIF_EMAIL="${NOTIFICATION_EMAIL:?Set NOTIFICATION_EMAIL}"
GCP_DIR="${ROOT_DIR}/workspaces/gcp"

MY_IP="${MY_IP:-$(curl -s --max-time 5 https://ifconfig.me || echo "10.0.0.0")}"
[[ "$MY_IP" == */* ]] || MY_IP="${MY_IP}/32"

terraform -chdir="$GCP_DIR" init -input=false -reconfigure \
  -backend-config="bucket=${STATE_BUCKET}" \
  -backend-config="prefix=workspaces/gcp-${ENV_NAME}" \
  -backend-config="impersonate_service_account=${DEPLOYER_SA}"

terraform -chdir="$GCP_DIR" plan -input=false \
  -var="enable_gcp=true" \
  -var="project_name=three-service-mesh" \
  -var="environment=${ENV_NAME}" \
  -var="gcp_project_id=${GCP_PROJECT_ID}" \
  -var="impersonate_service_account=${DEPLOYER_SA}" \
  -var="notification_email=${NOTIF_EMAIL}" \
  -var="master_authorized_cidrs=[{cidr_block=\"${MY_IP}\",display_name=\"workstation\"}]" \
  -out=tfplan

terraform -chdir="$GCP_DIR" apply -input=false tfplan
rm -f "${GCP_DIR}/tfplan"

AR_URL="$(terraform -chdir="$GCP_DIR" output -raw artifact_registry_url)"
gcloud auth print-access-token | podman login -u oauth2accesstoken --password-stdin us-central1-docker.pkg.dev

podman build -t "${AR_URL}/edge-gateway:v0.1.0" "${ROOT_DIR}/apps/edge-gateway"
podman push "${AR_URL}/edge-gateway:v0.1.0"
podman build -t "${AR_URL}/audit-service:v0.1.0" "${ROOT_DIR}/apps/audit-service"
podman push "${AR_URL}/audit-service:v0.1.0"
podman build -t "${AR_URL}/cloud-boot-app:v0.1.0" "${ROOT_DIR}/../cloud-boot-app"
podman push "${AR_URL}/cloud-boot-app:v0.1.0"

echo "GCP infrastructure & images ready for environment=${ENV_NAME}."
