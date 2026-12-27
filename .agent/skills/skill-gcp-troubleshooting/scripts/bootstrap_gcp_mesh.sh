#!/usr/bin/env bash
set -euo pipefail

# Codifies Step 2b: Isolated kubeconfig, Secret Manager seeding, ArgoCD +
# Cloud Service Mesh (asm-managed) wait, ESO WI binding, and overlay apply.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
PROJECT_ID="${GCP_PROJECT_ID:?Set GCP_PROJECT_ID}"
ENV_NAME="${1:-dev}"
CLUSTER_NAME="three-service-mesh-${ENV_NAME}-gke"
KUBECONFIG_PATH="${KUBECONFIG:-${HOME}/.kube/gke-${ENV_NAME}.yaml}"

if [[ "$KUBECONFIG_PATH" == "/etc/rancher/k3s/k3s.yaml" ]]; then
  echo "Refusing to overwrite on-prem k3s kubeconfig; export KUBECONFIG=~/.kube/gke-${ENV_NAME}.yaml" >&2
  exit 1
fi
export KUBECONFIG="$KUBECONFIG_PATH"

if ! command -v gke-gcloud-auth-plugin >/dev/null 2>&1; then
  gcloud components install gke-gcloud-auth-plugin --quiet
fi

gcloud container clusters get-credentials "$CLUSTER_NAME" --region us-central1 --project "$PROJECT_ID"

for sec in edge-gateway audit-service; do
  if ! gcloud secrets describe "$sec" --project "$PROJECT_ID" >/dev/null 2>&1; then
    key=$([[ "$sec" == "edge-gateway" ]] && echo "EDGE_API_KEY" || echo "AUDIT_SIGNING_KEY")
    printf '{"%s":"%s"}' "$key" "$(openssl rand -hex 24)" | gcloud secrets create "$sec" --data-file=- --project "$PROJECT_ID"
  fi
done
if ! gcloud secrets describe cloud-boot-app --project "$PROJECT_ID" >/dev/null 2>&1; then
  printf '{"DATABASE_PASSWORD":"%s","APP_API_KEY":"%s"}' "$(openssl rand -hex 24)" "$(openssl rand -hex 24)" | \
    gcloud secrets create cloud-boot-app --data-file=- --project "$PROJECT_ID"
fi

helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
helm repo update >/dev/null

HELM_ARGO_ARGS=(--set server.service.type=ClusterIP)
VALUES_FILE="${ROOT_DIR}/gitops-platform/values-gcp.yaml"
OVERLAY_DIR="${ROOT_DIR}/gitops-platform/fleet/apps/overlays/gcp"
if [[ "$ENV_NAME" == "staging" ]]; then
  VALUES_FILE="${ROOT_DIR}/gitops-platform/values-gcp-staging.yaml"
  OVERLAY_DIR="${ROOT_DIR}/gitops-platform/fleet/apps/overlays/gcp-staging"
  # Fit Free Trial 250GB SSD_TOTAL_GB 2-node Autopilot cap
  HELM_ARGO_ARGS+=(--set dex.enabled=false --set notifications.enabled=false --set applicationSet.enabled=false)
fi

helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace "${HELM_ARGO_ARGS[@]}" --wait
helm template gitops-platform "${ROOT_DIR}/gitops-platform" \
  -f "${ROOT_DIR}/gitops-platform/values.yaml" -f "$VALUES_FILE" | kubectl apply -f -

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
ESO_EMAIL="$(terraform -chdir="${ROOT_DIR}/workspaces/gcp" output -raw external_secrets_wi_email)"
kubectl annotate sa external-secrets -n external-secrets \
  "iam.gke.io/gcp-service-account=${ESO_EMAIL}" --overwrite
kubectl rollout restart deployment/external-secrets -n external-secrets
kubectl apply -k "$OVERLAY_DIR"
