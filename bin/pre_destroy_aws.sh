#!/usr/bin/env bash
set -euo pipefail

# Removes controller-created AWS resources (NLB, security groups, EBS volumes) while the
# controllers are still running, so `terraform destroy` can delete the VPC.
# A state left on another environment would otherwise choose what is deleted
export ENV="${ENV:?set ENV to the environment to tear down, such as dev}"
# Names come from tfvars through the Terraform output "deployment"
names="$(python3 "$(dirname "${BASH_SOURCE[0]}")/deployment.py" aws)"
eval "${names}"
: "${CLUSTER_NAME:?}" "${VPC_ID:?}" "${REGION:?}"

context="$(kubectl config current-context)"
if [[ "${context}" != *"/${CLUSTER_NAME}" && "${context}" != "${CLUSTER_NAME}" ]]; then
  echo "Refusing: kubectl context '${context}' is not cluster '${CLUSTER_NAME}'." >&2
  exit 1
fi

# Stop ArgoCD self-heal from recreating what is deleted below
kubectl delete application -n argocd --all --ignore-not-found --wait=true --timeout=120s
kubectl delete svc istio-gateway -n istio-system --ignore-not-found --wait=true --timeout=300s
# StatefulSet first, otherwise pvc-protection holds the claim
kubectl delete sts --all -n cloud-boot-app --ignore-not-found --wait=true --timeout=300s
kubectl delete sts --all -n openbao --ignore-not-found --wait=true --timeout=300s
for ns in cloud-boot-app openbao; do
  kubectl delete pvc --all -n "${ns}" --ignore-not-found --wait=true --timeout=300s
done

remaining=1
for _ in $(seq 1 40); do
  remaining="$(aws elbv2 describe-load-balancers --region "${REGION}" \
    --query "length(LoadBalancers[?VpcId=='${VPC_ID}'])" --output text)"
  [[ "${remaining}" == "0" ]] && break
  sleep 15
done
if [[ "${remaining}" != "0" ]]; then
  echo "Load balancers still present in ${VPC_ID}; do not destroy yet." >&2
  exit 1
fi

# Security groups the controller created are not in Terraform state; ENIs can hold them briefly
for sg in $(aws ec2 describe-security-groups --region "${REGION}" \
  --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:elbv2.k8s.aws/cluster,Values=${CLUSTER_NAME}" \
  --query 'SecurityGroups[].GroupId' --output text); do
  for attempt in $(seq 1 12); do
    aws ec2 delete-security-group --region "${REGION}" --group-id "${sg}" && break
    if [[ "${attempt}" == "12" ]]; then
      echo "Could not delete ${sg}." >&2
      exit 1
    fi
    sleep 10
  done
done
echo "Pre-destroy cleanup complete."
