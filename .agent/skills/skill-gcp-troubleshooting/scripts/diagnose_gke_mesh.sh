#!/usr/bin/env bash
set -euo pipefail

# Read-only GKE Autopilot, Istio, ESO, and Secret Manager diagnostic probe.
PROJECT_ID="${1:-}"
if [[ -z "$PROJECT_ID" ]]; then
  echo "Usage: KUBECONFIG=~/.kube/gke-dev.yaml $0 <gcp_project_id>" >&2
  exit 1
fi

echo "=== 1. Tooling & Kubeconfig ==="
echo "KUBECONFIG=${KUBECONFIG:-<unset>}"
command -v gke-gcloud-auth-plugin >/dev/null && echo "gke-gcloud-auth-plugin: OK" || echo "gke-gcloud-auth-plugin: MISSING"

echo "=== 2. GCP Secret Manager Secrets ==="
gcloud secrets list --project "$PROJECT_ID" --format="table(name,createTime)"

echo "=== 3. ESO Workload Identity Annotation ==="
kubectl get sa external-secrets -n external-secrets -o jsonpath='{.metadata.annotations.iam\.gke\.io/gcp-service-account}{"\n"}' || true

echo "=== 4. ArgoCD Applications ==="
kubectl get applications -n argocd || true

echo "=== 5. Istio & App Pods ==="
kubectl get pods -n istio-system || true
kubectl get externalsecrets,pods -n cloud-boot-app || true

echo "=== 6. Istio CNI Warden Check ==="
kubectl get application istio-cni -n argocd -o jsonpath='{.status.operationState.message}{"\n"}' 2>/dev/null || true
