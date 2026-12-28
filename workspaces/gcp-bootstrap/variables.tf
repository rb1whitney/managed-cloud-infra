variable "billing_account_id" {
  description = "GCP Billing Account ID (e.g., 012345-6789AB-CDEF01)"
  type        = string
}

variable "developer_user_email" {
  description = "Personal GCP user email granted keyless SA impersonation"
  type        = string
}

variable "project_name" {
  description = "Name of the project; from config/project.tfvars"
  type        = string
}

variable "project_prefix" {
  description = "Prefix for the GCP project ID, at most 23 characters. Empty: <project_name>-dev"
  type        = string
  default     = ""
}

variable "region" {
  description = "GCP region for the state bucket and the image registries the allowlist trusts"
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
  description = "Let the deployer manage identity pools, which enable_cross_cloud in workspaces/gcp needs, and allow the images its test uses"
  type        = bool
  default     = false
}

variable "enable_binauthz_enforcement" {
  description = "Block every container image that is not on the allowlist in workspaces/gcp-bootstrap/image_policy.tf"
  type        = bool
  default     = false
}

variable "binauthz_dry_run" {
  description = "Only log images that enable_binauthz_enforcement would block"
  type        = bool
  default     = false
}

variable "binauthz_extra_images" {
  description = "More image patterns to allow, such as ghcr.io/example/tool:*"
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for p in var.binauthz_extra_images : can(regex("^[a-z0-9.-]+/([^*/]+/)*[^*/]+([:@/][*]{1,2})?$", p))])
    error_message = "Name at least a registry and a repository; a wildcard may only follow the last :, @ or / after them."
  }
}

variable "allow_temporal_images" {
  description = "Also allow the images that the Temporal toggles in workspaces/gcp use"
  type        = bool
  default     = false
}
