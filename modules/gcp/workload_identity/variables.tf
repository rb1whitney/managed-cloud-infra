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
