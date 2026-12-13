# GCP Troubleshooting Guide (K8s Focused)

## 1. Cloud Run VPC Connector Failure
- **Symptom**: Service cannot reach internal GKE service.
- **Diagnose**: `gcloud compute networks subnets list --network <vpc>` to ensure subnet range covers connector.
- **Remediate**: Update VPC Connector subnet range and recreate connector.

## 2. GKE Autopilot Pod Scheduling Failure
- **Symptom**: Pods stuck in Pending.
- **Diagnose**: `kubectl describe pod <pod> | grep Events -A 10`
- **Remediate**: Ensure project has sufficient quota for specific machine family or check resource request alignment with Autopilot limitations.

## 3. Workload Identity Permission Denied
- **Symptom**: Pod logs show "Unauthorized" when accessing Cloud Storage/Secret Manager.
- **Diagnose**: `gcloud iam service-accounts get-iam-policy <sa-email>` to verify binding.
- **Remediate**: Re-apply IAM binding with correct role and condition.
