variable "foundation_repo_url" {
  description = "URL of the GitOps foundation repository"
  type        = string
  default     = "https://github.com/managed-cloud-infra/managed-cloud-infra.git"
}

variable "domain" {
  description = "Base domain for the cluster"
  type        = string
  default     = "local"
}

variable "irsa_arns" {
  description = "Map of IRSA/WI ARNs to pass to foundation"
  type        = map(string)
  default     = {}
}
