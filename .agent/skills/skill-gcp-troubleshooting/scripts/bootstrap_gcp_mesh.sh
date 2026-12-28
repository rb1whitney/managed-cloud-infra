#!/usr/bin/env bash
set -euo pipefail

# Codifies Step 2b: Isolated kubeconfig, Secret Manager seeding, ArgoCD +
# Cloud Service Mesh (asm-managed) wait, ESO WI binding, and overlay apply.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
ENV_NAME="${1:-dev}"
# Names come from tfvars through the Terraform output "deployment"; every script below checks ENV against it
export ENV="$ENV_NAME"
names="$(python3 "${ROOT_DIR}/bin/deployment.py" gcp)"
eval "$names"
KUBECONFIG_PATH="${KUBECONFIG:-${HOME}/.kube/gke-${ENV_NAME}.yaml}"

if [[ "$KUBECONFIG_PATH" == "/etc/rancher/k3s/k3s.yaml" ]]; then
  echo "Refusing to overwrite on-prem k3s kubeconfig; export KUBECONFIG=~/.kube/gke-${ENV_NAME}.yaml" >&2
  exit 1
fi
export KUBECONFIG="$KUBECONFIG_PATH"

if ! command -v gke-gcloud-auth-plugin >/dev/null 2>&1; then
  gcloud components install gke-gcloud-auth-plugin --quiet
fi

gcloud container clusters get-credentials "$CLUSTER_NAME" --region "$REGION" --project "$PROJECT_ID"

# Existing values are kept; the names carry the environment, which is all External Secrets may read
python3 "${ROOT_DIR}/bin/generate_secrets.py" gcp \
  --only edge-gateway --only cloud-boot-app --only audit-service
if ! gcloud secrets describe "${SECRET_PREFIX}-gateway-tls" --project "$PROJECT_ID" >/dev/null 2>&1; then
  "${ROOT_DIR}/bin/seed_gateway_cert.sh" gcp
fi

helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
helm repo update >/dev/null

HELM_ARGO_ARGS=(--set server.service.type=ClusterIP)
if [[ "$ENV_NAME" == "staging" ]]; then
  # Fit Free Trial 250GB SSD_TOTAL_GB 2-node Autopilot cap
  HELM_ARGO_ARGS+=(--set dex.enabled=false --set notifications.enabled=false --set applicationSet.enabled=false)
fi
VALUES=(-f "${ROOT_DIR}/gitops-platform/values.yaml")
for file in $PLATFORM_VALUES_FILES; do VALUES+=(-f "${ROOT_DIR}/gitops-platform/${file}"); done
RUNTIME_VALUES="$(mktemp)"
trap 'rm -f "$RUNTIME_VALUES"' EXIT
"${ROOT_DIR}/bin/render_platform_values.sh" gcp >"$RUNTIME_VALUES"

helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace "${HELM_ARGO_ARGS[@]}" --wait
helm template gitops-platform "${ROOT_DIR}/gitops-platform" \
  "${VALUES[@]}" -f "$RUNTIME_VALUES" | kubectl apply -f -

echo "Waiting for Cloud Service Mesh (asm-managed) ACTIVE state..."
for _ in $(seq 1 30); do
  if kubectl get mutatingwebhookconfiguration istiod-asm-managed >/dev/null 2>&1; then
    break
  fi
  sleep 15
done

# Clean up any stale self-hosted Istio webhooks and bounce gateway if it pulled :auto early
kubectl delete validatingwebhookconfiguration istio-validator-istio-system istiod-default-validator --ignore-not-found
kubectl delete pod -n istio-system -l istio=gateway --ignore-not-found

kubectl rollout status deployment/external-secrets-webhook -n external-secrets --timeout=240s
kubectl annotate sa external-secrets -n external-secrets \
  "iam.gke.io/gcp-service-account=${EXTERNAL_SECRETS_EMAIL}" --overwrite
kubectl rollout restart deployment/external-secrets -n external-secrets
"${ROOT_DIR}/bin/render_overlay.py" gcp | kubectl apply -f -
