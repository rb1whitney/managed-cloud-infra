#!/usr/bin/env bash
set -euo pipefail

# Codifies Step 1 (workspaces/gcp-bootstrap) with automatic ADC quota-project
# billing override when google_billing_budget hits 403 SERVICE_DISABLED.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
BILLING_ID="${1:?Usage: $0 <billing_account_id> <developer_user_email>}"
DEV_EMAIL="${2:?Usage: $0 <billing_account_id> <developer_user_email>}"
BOOTSTRAP_DIR="${ROOT_DIR}/workspaces/gcp-bootstrap"

terraform -chdir="$BOOTSTRAP_DIR" init -input=false
terraform -chdir="$BOOTSTRAP_DIR" plan -input=false \
  -var-file="../../config/project.tfvars" \
  -var="billing_account_id=${BILLING_ID}" \
  -var="developer_user_email=${DEV_EMAIL}" \
  -out=tfplan

if ! terraform -chdir="$BOOTSTRAP_DIR" apply -input=false tfplan; then
  PROJECT_ID="$(terraform -chdir="$BOOTSTRAP_DIR" output -raw project_id)"
  echo "Applying billing budget with ADC quota-project override (${PROJECT_ID})..."
  gcloud auth application-default set-quota-project "$PROJECT_ID"
  USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT="$PROJECT_ID" \
    terraform -chdir="$BOOTSTRAP_DIR" plan -input=false \
      -var-file="../../config/project.tfvars" \
      -var="billing_account_id=${BILLING_ID}" \
      -var="developer_user_email=${DEV_EMAIL}" \
      -out=tfplan
  USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT="$PROJECT_ID" \
    terraform -chdir="$BOOTSTRAP_DIR" apply -input=false tfplan
fi

rm -f "${BOOTSTRAP_DIR}/tfplan"
terraform -chdir="$BOOTSTRAP_DIR" output
