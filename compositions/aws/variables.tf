variable "project_name" { type = string }
variable "environment" { type = string }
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
variable "domain" {
  type    = string
  default = "local"
}
variable "eks_endpoint_public_access" {
  type    = bool
  default = false
}
variable "enable_ssm_bastion" {
  type    = bool
  default = true
}
variable "enable_kubernetes_addons" {
  type    = bool
  default = false
}
variable "cluster_size" {
  type    = string
  default = "small"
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
variable "notification_email" {
  type    = string
  default = ""
}
variable "flow_log_traffic_type" {
  type    = string
  default = "REJECT"
}
variable "enable_guardduty_eks_runtime" {
  type    = bool
  default = false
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
