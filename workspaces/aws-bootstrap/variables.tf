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
