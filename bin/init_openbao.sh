#!/usr/bin/env bash
set -euo pipefail

# Initialises OpenBao once. Recovery keys and root token go straight to Secrets Manager and are
# never printed. Unsealing afterwards is automatic through the KMS seal.
# Names come from tfvars through the Terraform output "deployment"
names="$(python3 "$(dirname "${BASH_SOURCE[0]}")/deployment.py" aws)"
eval "${names}"
secret_id="${OPENBAO_INIT_SECRET}"

status="$(kubectl exec -n openbao openbao-0 -- bao status -format=json 2>/dev/null || true)"
if grep -q '"initialized": true' <<<"${status}"; then
  echo "OpenBao is already initialised."
  exit 0
fi

store() {
  aws secretsmanager put-secret-value --region "${REGION}" --secret-id "${secret_id}" \
    --secret-string file:///dev/stdin --query Name --output text
}

# Prove the secret is writable first, otherwise the recovery keys could be lost
printf '{"state":"pending"}' | store >/dev/null
init="$(kubectl exec -n openbao openbao-0 -- bao operator init -format=json)"
if ! printf '%s' "${init}" | store >/dev/null; then
  umask 077
  printf '%s' "${init}" >"${HOME}/.kube/openbao-init-RESCUE.json"
  echo "Could not store in Secrets Manager; saved to ~/.kube/openbao-init-RESCUE.json. Move it somewhere safe." >&2
  exit 1
fi
echo "Initialised. Recovery material is in Secrets Manager: ${secret_id}"
