variable "project_name" {
  description = "Name of the project, used as a prefix for resource names"
  type        = string
}
variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
}
variable "gcp_region" {
  description = "GCP region"
  type        = string
}
variable "project_id" {
  description = "GCP project ID"
  type        = string
}
variable "network_id" {
  description = "Existing network for GKE; empty creates one"
  type        = string
  default     = ""
}
variable "subnetwork_id" {
  description = "Existing subnetwork for GKE, used together with network_id"
  type        = string
  default     = ""
}
variable "kms_key_id" {
  description = "Optional KMS key ID for GKE database encryption (empty creates managed key)"
  type        = string
  default     = ""
}
variable "subnet_cidr" {
  description = "CIDR block for the GCP subnet"
  type        = string
  default     = "10.20.0.0/24"
}
variable "pod_cidr" {
  description = "CIDR block for GKE pods"
  type        = string
  default     = "10.100.0.0/16"
}
variable "service_cidr" {
  description = "CIDR block for GKE services"
  type        = string
  default     = "10.101.0.0/16"
}
variable "deletion_protection" {
  description = "Refuse to destroy the GKE cluster while this is true"
  type        = bool
  default     = true
}
variable "enable_private_endpoint" {
  description = "Disable public GKE control-plane endpoint (true for staging/prod via IAP/bastion)"
  type        = bool
  default     = false
}
variable "domain" {
  description = "Base domain for the cluster"
  type        = string
  default     = "local"
}
variable "enable_kubernetes_addons" {
  description = "Install the shared add-ons with Terraform; needs access to the running cluster"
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
  description = "Outbound HTTPS for Temporal workloads. Their images are allowed by allow_temporal_images in workspaces/gcp-bootstrap"
  type        = bool
  default     = false
}
variable "enable_temporal_observability" {
  description = "Required for testing AI Temporal workloads with Cloud Monitoring + GMP stress dashboard"
  type        = bool
  default     = false
}

variable "enable_cross_cloud" {
  description = "Connect to the AWS account: trust one EKS service account, without stored keys"
  type        = bool
  default     = false
}

variable "cross_cloud_eks_issuer" {
  description = "OIDC issuer of the EKS cluster to trust (output cross_cloud.oidc_issuer of the AWS workspace)"
  type        = string
  default     = ""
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

variable "database" {
  description = "Size and protection of the cloud-boot-app database. backup_days is at least 1, so backups are always on"
  type = object({
    instance_type       = string
    high_availability   = bool
    backup_days         = number
    deletion_protection = bool
  })

  validation {
    condition     = var.database.backup_days >= 1 && var.database.backup_days <= 35
    error_message = "backup_days must be between 1 and 35."
  }
}
