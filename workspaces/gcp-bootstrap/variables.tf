variable "billing_account_id" {
  description = "GCP Billing Account ID (e.g., 012345-6789AB-CDEF01)"
  type        = string
}

variable "developer_user_email" {
  description = "Personal GCP user email granted keyless SA impersonation"
  type        = string
}

variable "project_prefix" {
  description = "Prefix for dev GCP project ID (kept <= 30 chars total)"
  type        = string
  default     = "three-service-mesh-dev"
}

variable "region" {
  description = "GCP region for state bucket"
  type        = string
  default     = "us-central1"
}

variable "monthly_budget_usd" {
  description = "Monthly budget threshold in USD for trial credit alerts"
  type        = string
  default     = "50"
}

variable "impersonation_expiry_rfc3339" {
  description = "RFC3339 UTC timestamp when personal developer SA impersonation expires"
  type        = string
  default     = "2027-01-01T00:00:00Z"
}

variable "ci_wif_principal" {
  description = "Optional Workload Identity Federation principalSet for keyless CI deploys"
  type        = string
  default     = ""
}

variable "restrict_default_node_account" {
  description = "Strip every role, Editor included, from the default compute account that GKE nodes run as, except the node roles. Cannot be undone by turning it off"
  type        = bool
  default     = false
}

variable "enable_cross_cloud" {
  description = "Let the deployer manage identity pools, which enable_cross_cloud in workspaces/gcp needs"
  type        = bool
  default     = false
}
