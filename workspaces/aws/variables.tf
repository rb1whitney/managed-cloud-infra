variable "enable_aws" {
  description = "Enable AWS infrastructure"
  type        = bool
  default     = false
}

variable "enable_gcp" {
  description = "Enable GCP infrastructure"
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

variable "aws_role_arn" {
  description = "ARN of the AWS IAM role to assume"
  type        = string
  default     = ""
}

# AWS Parameters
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

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-2"
  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-\\d$", var.aws_region))
    error_message = "Region must be a valid AWS region."
  }
}

variable "vpc_cidr" {
  description = "CIDR block for AWS VPC"
  type        = string
  default     = "10.0.0.0/16"
  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "Must be a valid CIDR."
  }
}

variable "subnet_ids" {
  description = "List of subnet IDs for EKS"
  type        = list(string)
  default     = []
}
variable "private_subnet_ids" {
  description = "List of private subnet IDs for EKS node groups"
  type        = list(string)
  default     = []
}

variable "subnet_cidr" {
  description = "CIDR block for GCP subnet"
  type        = string
  default     = "10.10.0.0/24"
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

variable "notification_email" {
  description = "Address for CloudWatch alarms; pass with TF_VAR_notification_email, never commit it"
  type        = string
  default     = ""
}

variable "billing_account_id" {
  description = "GCP Billing Account ID"
  type        = string
  default     = ""
}

variable "enable_ssm_bastion" {
  description = "Enable SSM bastion for private EKS access"
  type        = bool
  default     = true
}

variable "cluster_size" {
  description = "T-shirt size for EKS node group (small, medium, large)"
  type        = string
  default     = "small"
}

variable "kubernetes_version" {
  description = "Kubernetes version of the EKS cluster"
  type        = string
  default     = "1.36"
}

variable "eks_endpoint_public_access" {
  description = "Make the EKS API reachable from outside the VPC, limited to eks_endpoint_public_cidrs"
  type        = bool
  default     = false
}

variable "eks_endpoint_public_cidrs" {
  description = "CIDRs allowed to reach the public EKS endpoint"
  type        = list(string)
  default     = []
}

variable "single_nat_gateway" {
  description = "Share one NAT gateway between all zones: cheaper, but outbound traffic stops if its zone fails"
  type        = bool
  default     = false
}

variable "capacity_type" {
  description = "How to buy the EKS nodes: ON_DEMAND, or SPOT for cheaper nodes AWS can take back"
  type        = string
  default     = "ON_DEMAND"
}

variable "cluster_log_types" {
  description = "EKS control plane log types to send to CloudWatch"
  type        = list(string)
  default     = ["audit", "authenticator"]
}

variable "log_retention_days" {
  description = "Days CloudWatch keeps the logs"
  type        = number
  default     = 7
}

variable "flow_log_traffic_type" {
  description = "Traffic the VPC flow logs record: ACCEPT, REJECT or ALL"
  type        = string
  default     = "REJECT"
}

variable "enable_cross_cloud" {
  description = "Connect to the GCP account: trust one GKE service account, without stored keys"
  type        = bool
  default     = false
}

variable "cross_cloud_gke_issuer" {
  description = "OIDC issuer of the GKE cluster to trust (output cross_cloud.oidc_issuer of the GCP workspace)"
  type        = string
  default     = ""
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
  description = "Name in the gateway certificate. Empty: the load balancer name, passed as GATEWAY_HOST to bin/seed_gateway_cert.sh"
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
