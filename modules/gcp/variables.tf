variable "project_name" {
  type = string
}

variable "environment" {
  type = string
}

variable "region" {
  type = string
}

variable "project_id" {
  type = string
}

variable "network_id" {
  type    = string
  default = ""
}

variable "subnetwork_id" {
  type    = string
  default = ""
}

variable "kms_key_id" {
  type        = string
  default     = ""
  description = "Optional KMS key ID for GKE etcd encryption"
}

variable "subnet_cidr" {
  type    = string
  default = "10.20.0.0/24"
}

variable "pod_cidr" {
  type    = string
  default = "10.100.0.0/16"
}

variable "service_cidr" {
  type    = string
  default = "10.101.0.0/16"
}

variable "deletion_protection" {
  type    = bool
  default = true
}

variable "enable_private_endpoint" {
  description = "Disable public GKE control-plane endpoint (true for staging/prod via IAP/bastion)"
  type        = bool
  default     = false
}

variable "master_authorized_cidrs" {
  description = "Authorized CIDRs for GKE control plane access"
  type = list(object({
    cidr_block   = string
    display_name = string
  }))
  default = [{
    cidr_block   = "10.0.0.0/8"
    display_name = "internal-network"
  }]
}

variable "enable_temporal_cloudsql" {
  description = "Required for testing AI Temporal workloads against managed Cloud SQL PostgreSQL 16 (leave false for in-cluster Postgres)"
  type        = bool
  default     = false
}

variable "enable_temporal_artifacts_bucket" {
  description = "Required for testing AI Temporal workloads with Step 7 multi-worker shared GCS artifact offload"
  type        = bool
  default     = false
}

variable "enable_temporal_binauthz_allowlist" {
  description = "Required for testing AI Temporal workloads when Binary Authorization blocks temporalio/* images"
  type        = bool
  default     = false
}

variable "enable_temporal_observability" {
  description = "Required for testing AI Temporal workloads with Cloud Monitoring + GMP stress dashboard"
  type        = bool
  default     = false
}

variable "enable_cross_cloud" {
  description = "Trust one EKS service account, pin the outbound address, and publish what the AWS side needs to connect"
  type        = bool
  default     = false
}

variable "cross_cloud_eks_issuer" {
  description = "OIDC issuer of the EKS cluster to trust (output cross_cloud.oidc_issuer of the AWS workspace)"
  type        = string
  default     = ""

  validation {
    condition     = var.cross_cloud_eks_issuer == "" || can(regex("^https://oidc\\.eks\\.[a-z0-9-]+\\.amazonaws\\.com/id/[A-F0-9]{32}$", var.cross_cloud_eks_issuer))
    error_message = "cross_cloud_eks_issuer must be the issuer URL of one EKS cluster."
  }
}

variable "cross_cloud_egress_ips" {
  description = "Outbound addresses of an existing network (network_id); leave empty when this workspace creates the network"
  type        = list(string)
  default     = []
}

variable "reserve_nat_ip" {
  description = "Give outbound traffic one fixed address; changing this drops open outbound connections"
  type        = bool
  default     = false
}

variable "enable_binauthz_enforcement" {
  description = "Block every container image that is not on the allowlist in modules/gcp/binauthz.tf"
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
