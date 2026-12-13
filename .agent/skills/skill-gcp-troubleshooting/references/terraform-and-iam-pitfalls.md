# Terraform & IAM Pitfalls on GCP

## 1. `google_billing_budget` 403 `SERVICE_DISABLED` (`projects/764086051850`)
- **Symptom**: `workspaces/gcp-bootstrap` creates `google_project.dev` and enables `billingbudgets.googleapis.com`, then fails on `google_billing_budget.dev` because ADC defaults to the gcloud CLI consumer project (`764086051850`).
- **Fix**: Set ADC quota project and pass Terraform Google provider env overrides after project creation:
  ```bash
  PROJECT_ID=$(terraform -chdir=workspaces/gcp-bootstrap output -raw project_id)
  gcloud auth application-default set-quota-project "$PROJECT_ID"
  USER_PROJECT_OVERRIDE=true GOOGLE_BILLING_PROJECT="$PROJECT_ID" \
    terraform -chdir=workspaces/gcp-bootstrap apply -input=false tfplan
  ```
- **Note**: `GOOGLE_USER_PROJECT_OVERRIDE` does **not** work in Google provider v5; use `USER_PROJECT_OVERRIDE=true`.

## 2. Service Account `account_id` 30-Character Limit
- **Symptom**: `Error: "account_id" ("three-service-mesh-external-secrets-wi") doesn't match regexp "^[a-z](?:[-a-z0-9]{4,28}[a-z0-9])$"`.
- **Rule**: GCP Service Account IDs must be **6–30 characters**.
- **Fix**: Truncate `var.project_name` with `trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 23)), "-")` and use short suffixes (`-eso-wi`, `-openbao-wi`).

## 3. Terraform `depends_on` Race Conditions on Fresh Projects
- **Symptom A (`SERVICE_DISABLED`)**: `google_artifact_registry_repository` or `google_kms_key_ring` executes before `google_project_service.required` finishes enabling `artifactregistry.googleapis.com` / `cloudkms.googleapis.com`.
  - **Fix**: Add `depends_on = [google_project_service.required]`.
- **Symptom B (`400 Identity Pool does not exist: <project>.svc.id.goog`)**: `google_service_account_iam_member` (`roles/iam.workloadIdentityUser`) runs before `google_container_cluster.autopilot_cluster` creates the GKE Workload Identity pool.
  - **Fix**: Add `depends_on = [google_container_cluster.autopilot_cluster]` on Workload Identity module calls.

## 4. `terraform plan` Hanging Silently
- **Symptom**: `terraform plan` hangs indefinitely in non-interactive shells.
- **Cause**: Required variables (`billing_account_id`, `developer_user_email`) without defaults wait on `stdin`.
- **Fix**: Always pass `-input=false` and explicit `-var` / `-var-file`.
