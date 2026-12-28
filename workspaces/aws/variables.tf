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
  type    = string
  default = "1.36"
}

variable "eks_endpoint_public_access" {
  type    = bool
  default = false
}

variable "eks_endpoint_public_cidrs" {
  type    = list(string)
  default = []
}

variable "single_nat_gateway" {
  type    = bool
  default = false
}

variable "capacity_type" {
  type    = string
  default = "ON_DEMAND"
}

variable "cluster_log_types" {
  type    = list(string)
  default = ["audit", "authenticator"]
}

variable "log_retention_days" {
  type    = number
  default = 7
}

variable "flow_log_traffic_type" {
  type    = string
  default = "REJECT"
}

variable "enable_guardduty_eks_runtime" {
  description = "Enable GuardDuty EKS Audit Logs and Runtime Monitoring"
  type        = bool
  default     = false
}

variable "enable_account_baseline" {
  description = "Enable AWS account security baseline (multi-region CloudTrail and regional GuardDuty)"
  type        = bool
  default     = false
}

variable "enable_s3_account_block" {
  description = "Block public access to every S3 bucket in the account; turning it off again lifts that protection everywhere"
  type        = bool
  default     = false
}

variable "allow_audit_log_deletion" {
  description = "Let Terraform delete the CloudTrail bucket with its logs; only for throwaway accounts"
  type        = bool
  default     = false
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
