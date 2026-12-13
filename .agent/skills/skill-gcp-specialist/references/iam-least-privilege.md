# GCP IAM Least Privilege Hardening

## Principle
Permissions must be scoped to the *workload*, not the cluster.

## Patterns
- **Workload Identity**: Map KSA -> GSA.
- **IAM Conditions**: Use resource-specific conditions.
  - *Example*: Limit SA to a specific namespace: `resource.name == 'projects/-/serviceAccounts/<sa-email>'`
  
## Troubleshooting
- **Permission Denied**: 
  - Run `gcloud iam service-accounts get-iam-policy <sa-email>`
  - Ensure the KSA is explicitly bound with `roles/iam.workloadIdentityUser`.
