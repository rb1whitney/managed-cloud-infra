#!/usr/bin/env bash
set -euo pipefail

# Usage: render_platform_values.sh [aws|gcp]
# Prints the Helm values for gitops-platform that belong to one deployment.
CLOUD="${1:-aws}"
# Names come from tfvars through the Terraform output "deployment"
names="$(python3 "$(dirname "${BASH_SOURCE[0]}")/deployment.py" "${CLOUD}")"
eval "${names}"

if [[ "${CLOUD}" == "gcp" ]]; then
  cat <<YAML
apps:
  temporal-fleet:
    kustomize:
      images:
        - "localhost:5000/factory-orchestrator-worker=${REGISTRY}/factory-orchestrator-worker"
YAML
  exit 0
fi

: "${ALLOWED_CIDR:?addresses that may reach the gateway, such as 203.0.113.10/32}"
cat <<YAML
apps:
  aws-load-balancer-controller:
    valuesObject:
      clusterName: "${CLUSTER_NAME}"
      region: "${REGION}"
      vpcId: "${VPC_ID}"
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${AWS_LB_CONTROLLER_ROLE_ARN}"
  external-secrets:
    valuesObject:
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${EXTERNAL_SECRETS_ROLE_ARN}"
  aws-for-fluent-bit:
    valuesObject:
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${FLUENT_BIT_ROLE_ARN}"
      cloudWatchLogs:
        enabled: true
        region: "${REGION}"
        logGroupName: "${LOG_GROUP}"
        autoCreateGroup: false
  openbao:
    valuesObject:
      server:
        serviceAccount:
          annotations:
            eks.amazonaws.com/role-arn: "${OPENBAO_ROLE_ARN}"
        ha:
          raft:
            config: |
              ui = true
              listener "tcp" {
                tls_disable     = 1
                address         = "[::]:8200"
                cluster_address = "[::]:8201"
              }
              storage "raft" {
                path = "/openbao/data"
              }
              seal "awskms" {
                region     = "${REGION}"
                kms_key_id = "${OPENBAO_KMS_KEY_ID}"
              }
              service_registration "kubernetes" {}
  istio-gateway:
    valuesObject:
      service:
        loadBalancerSourceRanges:
          - "${ALLOWED_CIDR}"
  trivy-operator:
    valuesObject:
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${TRIVY_OPERATOR_ROLE_ARN}"
YAML
