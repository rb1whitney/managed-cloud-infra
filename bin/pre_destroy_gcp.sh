#!/usr/bin/env bash
set -euo pipefail

# Prunes K8s-managed LoadBalancer Services and PVCs before `terraform destroy`
# to prevent orphaned GCP Forwarding Rules, Target Pools, and Persistent Disks.
kubectl delete application -n argocd --all --ignore-not-found --wait=false || true
kubectl delete svc istio-gateway -n istio-system --ignore-not-found --wait=true || true
kubectl delete sts --all -n cloud-boot-app --ignore-not-found --wait=true || true
kubectl delete sts --all -n openbao --ignore-not-found --wait=true || true
kubectl delete pvc --all -n cloud-boot-app --ignore-not-found --wait=true || true
kubectl delete pvc --all -n openbao --ignore-not-found --wait=true || true
echo "Pre-destroy K8s LoadBalancer and PVC cleanup complete."
