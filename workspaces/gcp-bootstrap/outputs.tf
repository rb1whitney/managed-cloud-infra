output "project_id" {
  value = google_project.dev.project_id
}

output "state_bucket_name" {
  value = google_storage_bucket.tfstate.name
}

output "deployer_service_account_email" {
  value = google_service_account.terraform_deployer.email
}
