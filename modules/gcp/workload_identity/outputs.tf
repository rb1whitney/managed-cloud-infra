output "email" {
  description = "Email of the Google service account"
  value       = google_service_account.this.email
}
