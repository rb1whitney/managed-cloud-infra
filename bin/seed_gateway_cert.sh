#!/usr/bin/env bash
set -euo pipefail

# Usage: seed_gateway_cert.sh [aws|gcp]
# Stores a self-signed certificate for the gateway in the cloud's secret store. Self-signed because the
# platform has no domain; clients must trust it explicitly. Replace with a CA-issued pair later.
CLOUD="${1:-aws}"
requested_host="${GATEWAY_HOST:-}"
# Names come from tfvars through the Terraform output "deployment"
names="$(python3 "$(dirname "${BASH_SOURCE[0]}")/deployment.py" "${CLOUD}")"
eval "${names}"
# The load balancer name on AWS is not known to Terraform, so it can be passed in. On GCP the gateway has only an
# address, and clients map this name to it (docs/gcp_getting_started.md).
GATEWAY_HOST="${requested_host:-${GATEWAY_HOST}}"
: "${GATEWAY_HOST:?set gateway_host in tfvars, or GATEWAY_HOST to the load balancer name}"

store() {
  if [[ "${CLOUD}" == "aws" ]]; then
    aws secretsmanager put-secret-value --region "${REGION}" \
      --secret-id "${SECRET_PREFIX}/gateway-tls" --secret-string file:///dev/stdin --query Name --output text
    return
  fi
  local name="${SECRET_PREFIX}-gateway-tls" verb=(create)
  if gcloud secrets describe "${name}" --project="${PROJECT_ID}" </dev/null >/dev/null 2>&1; then
    verb=(versions add)
  fi
  gcloud secrets "${verb[@]}" "${name}" --project="${PROJECT_ID}" --data-file=-
}

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir:?}"' EXIT
umask 077

# CN is capped at 64 characters and load balancer names are longer, so the name goes in the SAN
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=${PROJECT_NAME}-${ENVIRONMENT}" \
  -addext "subjectAltName=DNS:${GATEWAY_HOST}" \
  -keyout "${workdir}/tls.key" -out "${workdir}/tls.crt" 2>/dev/null

python3 -c 'import json,sys; print(json.dumps({"crt": open(sys.argv[1]).read(), "key": open(sys.argv[2]).read()}))' \
  "${workdir}/tls.crt" "${workdir}/tls.key" | store

public="${HOME}/.kube/mci-${ENVIRONMENT}-gateway.crt"
[[ "${CLOUD}" == "aws" ]] || public="${HOME}/.kube/mci-${CLOUD}-${ENVIRONMENT}-gateway.crt"
mkdir -p "${HOME}/.kube"
cp "${workdir}/tls.crt" "${public}"
echo "Public certificate: ${public}"
