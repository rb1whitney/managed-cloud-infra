output "project_id" {
  description = "ID of the GCP project"
  value       = google_project.dev.project_id
}

output "state_bucket_name" {
  description = "Bucket that holds the Terraform state"
  value       = google_storage_bucket.tfstate.name
}

output "deployer_service_account_email" {
  description = "Service account Terraform impersonates to deploy the cluster workspaces"
  value       = google_service_account.terraform_deployer.email
}
