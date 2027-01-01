variable "project_name" {
  description = "Name of the project, used as a prefix for resource names"
  type        = string
}

variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "subnet_ids" {
  description = "Existing public subnets, used together with private_subnet_ids"
  type        = list(string)
  default     = []
}

variable "private_subnet_ids" {
  description = "Existing private subnets for the EKS nodes; empty creates a VPC"
  type        = list(string)
  default     = []
}

variable "kubernetes_version" {
  description = "Kubernetes version of the EKS cluster"
  type        = string
  default     = "1.36"
}

variable "instance_types" {
  description = "EC2 instance types for the EKS nodes; empty uses the types of cluster_size"
  type        = list(string)
  default     = []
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
  description = "Make the EKS API reachable from outside the VPC, limited to eks_endpoint_public_cidrs"
  type        = bool
  default     = false
}

variable "enable_ssm_bastion" {
  description = "Enable SSM bastion for private EKS access"
  type        = bool
  default     = true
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
  description = "Share one NAT gateway between all zones: cheaper, but outbound traffic stops if its zone fails"
  type        = bool
  default     = false
}

variable "capacity_type" {
  description = "How to buy the EKS nodes: ON_DEMAND, or SPOT for cheaper nodes AWS can take back"
  type        = string
  default     = "ON_DEMAND"
  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.capacity_type)
    error_message = "capacity_type must be ON_DEMAND or SPOT."
  }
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

variable "notification_email" {
  description = "Address for CloudWatch alarms; empty subscribes nobody"
  type        = string
  default     = ""
}

variable "flow_log_traffic_type" {
  description = "Traffic the VPC flow logs record: ACCEPT, REJECT or ALL"
  type        = string
  default     = "REJECT"
}

variable "route53_hosted_zone_id" {
  description = "Optional Route53 Hosted Zone ID for cert-manager/external-dns; empty fails closed (no write access)"
  type        = string
  default     = ""
}

variable "enable_cross_cloud" {
  description = "Trust one GKE service account and publish what the GCP side needs to connect"
  type        = bool
  default     = false
}

variable "cross_cloud_gke_issuer" {
  description = "OIDC issuer of the GKE cluster to trust (output cross_cloud.oidc_issuer of the GCP workspace)"
  type        = string
  default     = ""

  validation {
    condition     = var.cross_cloud_gke_issuer == "" || can(regex("^https://container\\.googleapis\\.com/v1/projects/[a-z0-9-]+/locations/[a-z0-9-]+/clusters/[a-z0-9-]+$", var.cross_cloud_gke_issuer))
    error_message = "cross_cloud_gke_issuer must be the issuer URL of one GKE cluster."
  }
}

variable "enable_karpenter" {
  type        = bool
  default     = false
  description = "Enable Karpenter via EKS Blueprints Addons (disable during private-EKS bootstrap; enable post-SSM tunnel)"
}

variable "services" {
  description = "Services to run; on AWS each gets an image repository and a runtime secret"
  type        = list(string)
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
