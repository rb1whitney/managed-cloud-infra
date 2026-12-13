#!/bin/bash

# Managed Cloud Infrastructure - GitOps Foundation Bootstrap
# Focus: Cloud-Boot-App Production Readiness

set -euo pipefail

DOMAIN="${1:-}"
CLUSTER_SIZE="medium"
ENABLED_APPS=""
DISABLED_APPS=""

for arg in "$@"; do
    case "$arg" in
        --cluster-size=*) CLUSTER_SIZE="${arg#*=}" ;;
        --apps=*) ENABLED_APPS="${arg#*=}" ;;
        --disabled-apps=*) DISABLED_APPS="${arg#*=}" ;;
        small|medium|large) CLUSTER_SIZE="$arg" ;;
    esac
done


if [ -z "$DOMAIN" ]; then
    echo "Error: DOMAIN parameter is required"
    echo "Usage: $0 <domain> [small|medium|large]"
    exit 1
fi

echo "Initializing GitOps Foundation for $DOMAIN ($CLUSTER_SIZE)..."

# 1. Namespace Creation
echo "Creating Foundation Namespaces..."
for ns in argocd cf-openbao traefik cert-manager external-secrets prometheus-system crossplane-system gatekeeper-system cloud-boot-app; do
    kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
done

# 2. ArgoCD Bootstrap
echo "Bootstrapping ArgoCD..."
helm repo add argo https://argoproj.github.io/argo-helm --force-update
helm template argocd argo/argo-cd --version 7.3.4 \
    --namespace argocd \
    --set server.extraArgs={--insecure} \
    | kubectl apply --server-side --field-manager=argocd-controller -f -

# 3. Foundation Configuration
echo "Injecting Foundation Values..."
CLUSTER_NAME=$(terraform -chdir=workspaces/aws output -raw cluster_name 2>/dev/null || echo "managed-cloud-infra-eks")
LB_ROLE_ARN=$(terraform -chdir=workspaces/aws output -raw aws_lb_controller_role_arn 2>/dev/null || echo "")
DNS_ROLE_ARN=$(terraform -chdir=workspaces/aws output -raw external_dns_role_arn 2>/dev/null || echo "")
BAO_ROLE_ARN=$(terraform -chdir=workspaces/aws output -raw openbao_role_arn 2>/dev/null || echo "")
KMS_KEY_ARN=$(terraform -chdir=workspaces/aws output -raw kms_key_arn 2>/dev/null || echo "")

kubectl create configmap foundation-values -n argocd \
    --from-literal=domain="$DOMAIN" \
    --from-literal=clusterSize="$CLUSTER_SIZE" \
    --from-literal=clusterName="$CLUSTER_NAME" \
    --from-literal=awsLbRoleArn="$LB_ROLE_ARN" \
    --from-literal=externalDnsRoleArn="$DNS_ROLE_ARN" \
    --from-literal=openbaoRoleArn="$BAO_ROLE_ARN" \
    --from-literal=awsKmsKeyId="$KMS_KEY_ARN" \
    --from-literal=awsRegion="us-east-1" \
    --dry-run=client -o yaml | kubectl apply -f -

# 4. App-of-Apps Initialization
echo "Deploying GitOps Foundation App..."
cat <<EOF | kubectl apply -f -
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: managed-cloud-infra-foundation
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/managed-cloud-infra/managed-cloud-infra.git
    targetRevision: HEAD
    path: root
    helm:
      valueFiles:
        - values.yaml
        - values_${CLUSTER_SIZE}.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
EOF

echo "Foundation Bootstrap Complete."
echo "🔗 ArgoCD: https://argocd.$DOMAIN"
echo "🔗 Grafana: https://grafana.$DOMAIN"

echo ""
echo "🔑 Initial Credentials:"
echo "ArgoCD Username: admin"
echo "ArgoCD Password: \$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
echo ""
echo "Note: It may take a few minutes for the LoadBalancer to provision and the DNS to propagate via ExternalDNS."

