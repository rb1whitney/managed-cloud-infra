#!/usr/bin/env bash
set -euo pipefail

# Stores a self-signed certificate for the gateway in Secrets Manager. Self-signed because the
# platform has no domain; clients must trust it explicitly. Replace with a CA-issued pair later.
: "${ENV:?}" "${AWS_REGION:?}" "${GATEWAY_HOST:?}"

workdir="$(mktemp -d)"
trap 'rm -rf "${workdir:?}"' EXIT
umask 077

# CN is capped at 64 characters and load balancer names are longer, so the name goes in the SAN
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=three-service-mesh-${ENV}" \
  -addext "subjectAltName=DNS:${GATEWAY_HOST}" \
  -keyout "${workdir}/tls.key" -out "${workdir}/tls.crt" 2>/dev/null

python3 -c 'import json,sys; print(json.dumps({"crt": open(sys.argv[1]).read(), "key": open(sys.argv[2]).read()}))' \
  "${workdir}/tls.crt" "${workdir}/tls.key" |
  aws secretsmanager put-secret-value --region "${AWS_REGION}" \
    --secret-id "three-service-mesh/${ENV}/gateway-tls" --secret-string file:///dev/stdin --query Name --output text

mkdir -p "${HOME}/.kube"
cp "${workdir}/tls.crt" "${HOME}/.kube/mci-${ENV}-gateway.crt"
echo "Public certificate: ${HOME}/.kube/mci-${ENV}-gateway.crt"
