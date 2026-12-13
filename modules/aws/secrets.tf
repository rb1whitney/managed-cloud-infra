locals {
  app_secret_names = toset(["edge-gateway", "cloud-boot-app", "audit-service", "gateway-tls"])
}

resource "aws_secretsmanager_secret" "services" {
  for_each                = local.app_secret_names
  name                    = "${var.project_name}/${var.environment}/${each.key}"
  description             = "Runtime secret for ${each.key} in ${var.project_name}-${var.environment}"
  kms_key_id              = aws_kms_key.eks.arn
  recovery_window_in_days = var.environment == "prod" ? 30 : 0
}

output "secrets_manager_arns" {
  value = { for k, s in aws_secretsmanager_secret.services : k => s.arn }
}
