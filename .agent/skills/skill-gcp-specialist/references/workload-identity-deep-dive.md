# Workload Identity Deep Dive
## Principle
Never use default service accounts. Map KSA -> GSA.
## Debugging
- Check KSA/GSA mapping: `kubectl get sa <sa> -o jsonpath='{.metadata.annotations}'`
- Check GCP IAM Policy: `gcloud iam service-accounts get-iam-policy <gsa-email>`
