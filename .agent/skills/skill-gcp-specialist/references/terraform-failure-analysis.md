# Terraform GCP Provisioning: Failure Analysis

## Common Failure Scenarios

### 1. GKE Autopilot Quota Exceeded
- **Symptom**: `Error 403: Quota exceeded`.
- **Diagnostic**: `gcloud compute project-info describe --project <project_id> --flatten="quotas"`
- **Resolution**: Request quota increase via GCP Console/API or adjust region/resource request sizes in the Terraform workspace.

### 2. Service Account Binding Failure
- **Symptom**: `Error 400: Service account <sa> does not exist`.
- **Diagnostic**: `gcloud iam service-accounts list --project <project_id>`
- **Resolution**: Ensure the service account resource is created before the IAM binding; add `depends_on` if necessary.

### 3. VPC Connector Creation Hang
- **Symptom**: Cloud Run VPC connector creation times out.
- **Diagnostic**: Check `gcloud compute operations describe <operation-id>`
- **Resolution**: Verify the subnet has enough available IP addresses and is not being used by other regional resources.
