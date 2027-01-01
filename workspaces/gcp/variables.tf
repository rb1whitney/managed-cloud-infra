# Does nothing. Kept so that commands which still pass it do not fail
# tflint-ignore: terraform_unused_declarations
variable "enable_gcp" {
  description = "Deprecated: has no effect"
  type        = bool
  default     = false
}

variable "project_name" {
  description = "Name of the project"
  type        = string
}

variable "environment" {
  description = "Environment name (e.g., dev, prod)"
  type        = string
}

# GCP Parameters
variable "gcp_project_id" {
  description = "GCP Project ID"
  type        = string
  default     = ""
  validation {
    condition     = var.gcp_project_id == "" || can(regex("^[a-z][a-z0-9-]{5,29}$", var.gcp_project_id))
    error_message = "Project ID must be 6-30 characters, lowercase, and start with a letter."
  }
}

variable "gcp_region" {
  description = "GCP region"
  type        = string
  default     = "us-central1"
  validation {
    condition     = can(regex("^[a-z]+-[a-z]+\\d$", var.gcp_region))
    error_message = "Region must be a valid GCP region."
  }
}

variable "subnet_cidr" {
  description = "CIDR block for GCP subnet"
  type        = string
  default     = "10.10.0.0/24"
}

variable "network_id" {
  description = "Network ID for GKE"
  type        = string
  default     = ""
}

variable "subnetwork_id" {
  description = "Subnetwork ID for GKE"
  type        = string
  default     = ""
}

variable "kms_key_id" {
  description = "Optional KMS key ID for GKE database encryption (empty creates managed key)"
  type        = string
  default     = ""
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

variable "impersonate_service_account" {
  description = "Service account email to impersonate via keyless ADC (from gcp-bootstrap)"
  type        = string
  default     = ""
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

variable "enable_private_endpoint" {
  description = "Disable public GKE control-plane endpoint (true for staging/prod via IAP/bastion)"
  type        = bool
  default     = false
}

variable "deletion_protection" {
  description = "Protect GKE cluster against accidental deletion (true by default; override false only in ephemeral dev)"
  type        = bool
  default     = true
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

variable "services" {
  description = "Services to run; on AWS each gets an image repository and a runtime secret"
  type        = list(string)
}

variable "image_tag" {
  description = "Tag of the service images to build and deploy; tags are immutable, so a rebuild needs a new one"
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$", var.image_tag)) && var.image_tag != "latest"
    error_message = "Use a fixed tag such as v0.1.1, not latest."
  }
}

variable "app_components" {
  description = "Folders under gitops-platform/fleet/apps/components to add to the services: size, database, spreading"
  type        = list(string)

  validation {
    condition = alltrue([
      for name in var.app_components : fileexists("${path.root}/../../gitops-platform/fleet/apps/components/${name}/kustomization.yaml")
    ])
    error_message = "Each entry must be a folder with a kustomization.yaml under gitops-platform/fleet/apps/components."
  }

  validation {
    condition     = !contains(var.app_components, "postgres")
    error_message = "The postgres component is one pod without backups, for the local cluster only. Terraform makes the database here."
  }
}

variable "platform_values_files" {
  description = "Helm values files under gitops-platform, applied in this order on top of values.yaml"
  type        = list(string)

  validation {
    condition     = alltrue([for name in var.platform_values_files : fileexists("${path.root}/../../gitops-platform/${name}")])
    error_message = "Each entry must be a file in gitops-platform."
  }
}

variable "gateway_host" {
  description = "Name in the gateway certificate. Empty: <project_name>-<environment>"
  type        = string
  default     = ""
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
