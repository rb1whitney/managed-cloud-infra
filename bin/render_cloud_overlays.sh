#!/usr/bin/env bash
set -euo pipefail

# Substitutes AWS/GCP account, project, and cluster endpoints into GitOps overlays.
# Rewrites tracked files in place: run in a deploy checkout, never commit the result
# (real project IDs and cluster IPs would land in public history).
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -n "${AWS_ACCOUNT_ID:-}" ]]; then
  sed -i "s/AWS_ACCOUNT_ID/${AWS_ACCOUNT_ID}/g" \
    "${ROOT_DIR}/gitops-platform/fleet/apps/overlays/aws/kustomization.yaml" \
    "${ROOT_DIR}/gitops-platform/fleet/apps/overlays/aws-staging/kustomization.yaml"
fi
if [[ -n "${GCP_PROJECT_ID:-}" ]]; then
  sed -i "s/GCP_PROJECT_ID/${GCP_PROJECT_ID}/g" \
    "${ROOT_DIR}/gitops-platform/fleet/apps/overlays/gcp/kustomization.yaml" \
    "${ROOT_DIR}/gitops-platform/fleet/apps/overlays/gcp/cluster-secret-store.yaml" \
    "${ROOT_DIR}/gitops-platform/fleet/apps/overlays/gcp-staging/kustomization.yaml" \
    "${ROOT_DIR}/gitops-platform/fleet/apps/overlays/gcp-staging/cluster-secret-store.yaml"
fi
if [[ -n "${EKS_CLUSTER_ENDPOINT:-}" ]]; then
  sed -i "s|https://EKS_CLUSTER_ENDPOINT|${EKS_CLUSTER_ENDPOINT}|g" "${ROOT_DIR}/gitops-platform/fleet/clusters/three-service-mesh-applicationset.yaml"
fi
if [[ -n "${GKE_CLUSTER_ENDPOINT:-}" ]]; then
  sed -i "s|https://GKE_CLUSTER_ENDPOINT|${GKE_CLUSTER_ENDPOINT}|g" "${ROOT_DIR}/gitops-platform/fleet/clusters/three-service-mesh-applicationset.yaml"
fi
echo "Rendered cloud overlays."
