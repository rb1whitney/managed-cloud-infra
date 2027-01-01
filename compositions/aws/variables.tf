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
variable "domain" {
  description = "Base domain for the cluster"
  type        = string
  default     = "local"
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
variable "enable_kubernetes_addons" {
  description = "Install the shared add-ons with Terraform; needs access to the running cluster"
  type        = bool
  default     = false
}
variable "cluster_size" {
  description = "T-shirt size for EKS node group (small, medium, large)"
  type        = string
  default     = "small"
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
variable "notification_email" {
  description = "Address that receives alerts"
  type        = string
  default     = ""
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
