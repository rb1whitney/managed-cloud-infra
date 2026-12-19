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
