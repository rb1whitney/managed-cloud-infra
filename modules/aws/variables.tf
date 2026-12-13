variable "project_name" {
  type = string
}

variable "environment" {
  type = string
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "subnet_ids" {
  type    = list(string)
  default = []
}

variable "private_subnet_ids" {
  type    = list(string)
  default = []
}

variable "kubernetes_version" {
  type    = string
  default = "1.36"
}

variable "instance_types" {
  type    = list(string)
  default = []
}

variable "cluster_size" {
  description = "T-shirt size for EKS node group (small, medium, large)"
  type        = string
  default     = "small"
  validation {
    condition     = contains(["small", "medium", "large"], var.cluster_size)
    error_message = "cluster_size must be one of: small, medium, large."
  }
}

variable "eks_endpoint_public_access" {
  type    = bool
  default = false
}

variable "enable_ssm_bastion" {
  type    = bool
  default = true
}

variable "eks_endpoint_public_cidrs" {
  description = "CIDRs allowed to reach the public EKS endpoint"
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for c in var.eks_endpoint_public_cidrs : can(cidrnetmask(c)) && tonumber(split("/", c)[1]) >= 24])
    error_message = "Each eks_endpoint_public_cidrs entry must be a valid IPv4 CIDR with prefix /24 or narrower (0.0.0.0/0 forbidden)."
  }
}

variable "single_nat_gateway" {
  type    = bool
  default = false
}

variable "capacity_type" {
  type    = string
  default = "ON_DEMAND"
  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.capacity_type)
    error_message = "capacity_type must be ON_DEMAND or SPOT."
  }
}

variable "cluster_log_types" {
  type    = list(string)
  default = ["audit", "authenticator"]
}

variable "log_retention_days" {
  type    = number
  default = 7
}

variable "notification_email" {
  description = "Address for CloudWatch alarms; empty subscribes nobody"
  type        = string
  default     = ""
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

variable "route53_hosted_zone_id" {
  description = "Optional Route53 Hosted Zone ID for cert-manager/external-dns; empty fails closed (no write access)"
  type        = string
  default     = ""
}
