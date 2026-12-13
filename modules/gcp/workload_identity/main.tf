variable "service_account_id" {
  description = "Name of the Google service account"
  type        = string
}

variable "project_id" {
  description = "GCP Project ID"
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace"
  type        = string
}

variable "k8s_service_account" {
  description = "Kubernetes service account name"
  type        = string
}

resource "google_service_account" "this" {
  account_id   = var.service_account_id
  display_name = "Workload Identity SA for ${var.k8s_service_account}"
  project      = var.project_id
}

resource "google_service_account_iam_member" "this" {
  service_account_id = google_service_account.this.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${var.namespace}/${var.k8s_service_account}]"
}

output "email" {
  value = google_service_account.this.email
}
