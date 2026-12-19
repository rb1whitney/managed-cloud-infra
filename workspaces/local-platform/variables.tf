variable "kubeconfig_path" {
  description = "Path to kubeconfig for local k3s cluster"
  type        = string
  default     = "~/.kube/config"
}

variable "adopt_existing" {
  description = "Import releases that already run in the cluster. Leave false on a new cluster, where there is nothing to import"
  type        = bool
  default     = false
}

variable "kargo_admin_password_hash" {
  description = "Bcrypt hash of the Kargo admin password. Set through TF_VAR_kargo_admin_password_hash, never in a tracked file"
  type        = string
  sensitive   = true
  nullable    = false

  validation {
    condition     = length(trimspace(var.kargo_admin_password_hash)) > 0 && var.kargo_admin_password_hash != "null"
    error_message = "kargo_admin_password_hash must be a non-empty bcrypt hash (not \"null\")."
  }
}

variable "kargo_token_signing_key" {
  description = "Key that signs Kargo admin tokens. Set through TF_VAR_kargo_token_signing_key, never in a tracked file"
  type        = string
  sensitive   = true
  nullable    = false

  validation {
    condition     = length(trimspace(var.kargo_token_signing_key)) > 0 && var.kargo_token_signing_key != "null"
    error_message = "kargo_token_signing_key must be a non-empty signing key (not \"null\")."
  }
}
