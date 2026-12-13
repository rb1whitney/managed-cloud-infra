#!/usr/bin/env bash
set -euo pipefail

# Prints the cluster-specific Helm values for gitops-platform on EKS to stdout.
: "${CLUSTER_NAME:?}" "${AWS_REGION:?}" "${VPC_ID:?}" "${LBC_ROLE_ARN:?}" "${ESO_ROLE_ARN:?}" "${ALLOWED_CIDR:?}"
: "${OPENBAO_ROLE_ARN:?}" "${OPENBAO_KMS_KEY_ID:?}" "${FLUENTBIT_ROLE_ARN:?}"

cat <<YAML
apps:
  aws-load-balancer-controller:
    valuesObject:
      clusterName: "${CLUSTER_NAME}"
      region: "${AWS_REGION}"
      vpcId: "${VPC_ID}"
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${LBC_ROLE_ARN}"
  external-secrets:
    valuesObject:
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${ESO_ROLE_ARN}"
  aws-for-fluent-bit:
    valuesObject:
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${FLUENTBIT_ROLE_ARN}"
      cloudWatchLogs:
        enabled: true
        region: "${AWS_REGION}"
        logGroupName: "/aws/eks/${CLUSTER_NAME}/application"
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
                region     = "${AWS_REGION}"
                kms_key_id = "${OPENBAO_KMS_KEY_ID}"
              }
              service_registration "kubernetes" {}
  istio-gateway:
    valuesObject:
      service:
        loadBalancerSourceRanges:
          - "${ALLOWED_CIDR}"
YAML
if [ -n "${TRIVY_ROLE_ARN:-}" ]; then
cat <<YAML
  trivy-operator:
    valuesObject:
      serviceAccount:
        annotations:
          eks.amazonaws.com/role-arn: "${TRIVY_ROLE_ARN}"
YAML
fi
