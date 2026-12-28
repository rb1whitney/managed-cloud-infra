#!/usr/bin/env bash
set -euo pipefail

# Usage: seed_gateway_cert.sh [aws|gcp]
# Stores a self-signed certificate for the gateway in the cloud's secret store. Self-signed because the
# platform has no domain; clients must trust it explicitly. Replace with a CA-issued pair later.
CLOUD="${1:-aws}"
: "${ENV:?}"
case "${CLOUD}" in
  aws) : "${AWS_REGION:?}" "${GATEWAY_HOST:?}" ;;
  # The gateway has only an address here, so clients map this name to it (docs/gcp_getting_started.md)
  gcp) : "${GCP_PROJECT_ID:?}" "${GATEWAY_HOST:=three-service-mesh-${ENV}}" ;;
  *) echo "usage: $0 [aws|gcp]" >&2; exit 2 ;;
esac

store() {
  if [[ "${CLOUD}" == "aws" ]]; then
    aws secretsmanager put-secret-value --region "${AWS_REGION}" \
      --secret-id "three-service-mesh/${ENV}/gateway-tls" --secret-string file:///dev/stdin --query Name --output text
    return
  fi
  local name="three-service-mesh-${ENV}-gateway-tls" verb=(create)
  if gcloud secrets describe "${name}" --project="${GCP_PROJECT_ID}" </dev/null >/dev/null 2>&1; then
    verb=(versions add)
  fi
  gcloud secrets "${verb[@]}" "${name}" --project="${GCP_PROJECT_ID}" --data-file=-
}

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir:?}"' EXIT
umask 077

# CN is capped at 64 characters and load balancer names are longer, so the name goes in the SAN
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=three-service-mesh-${ENV}" \
  -addext "subjectAltName=DNS:${GATEWAY_HOST}" \
  -keyout "${workdir}/tls.key" -out "${workdir}/tls.crt" 2>/dev/null

python3 -c 'import json,sys; print(json.dumps({"crt": open(sys.argv[1]).read(), "key": open(sys.argv[2]).read()}))' \
  "${workdir}/tls.crt" "${workdir}/tls.key" | store

public="${HOME}/.kube/mci-${ENV}-gateway.crt"
[[ "${CLOUD}" == "aws" ]] || public="${HOME}/.kube/mci-${CLOUD}-${ENV}-gateway.crt"
mkdir -p "${HOME}/.kube"
cp "${workdir}/tls.crt" "${public}"
echo "Public certificate: ${public}"
