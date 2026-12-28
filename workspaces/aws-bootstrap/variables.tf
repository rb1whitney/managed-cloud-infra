variable "aws_region" {
  type    = string
  default = "us-east-2"
}

variable "project_name" {
  type    = string
  default = "three-service-mesh"
}

variable "developer_principal_arn" {
  description = "IAM user (or role) allowed to assume terraform-deployer"
  type        = string
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:(user|role)/.+$", var.developer_principal_arn))
    error_message = "Use an IAM user or role ARN, not root."
  }
}

variable "notification_email" {
  type = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 50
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
  description = "Let the deployer trust GKE clusters, which enable_cross_cloud in workspaces/aws needs"
  type        = bool
  default     = false
}
