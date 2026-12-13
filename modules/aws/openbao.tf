# Dedicated auto-unseal key, kept apart from the EKS secrets key
resource "aws_kms_key" "openbao" {
  description             = "OpenBao auto-unseal for ${var.project_name}-${var.environment}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "openbao" {
  name          = "alias/${var.project_name}-${var.environment}-openbao-key"
  target_key_id = aws_kms_key.openbao.key_id
}

resource "aws_iam_policy" "openbao_unseal" {
  name        = "${var.project_name}-${var.environment}-openbao-unseal"
  description = "Wrap and unwrap the OpenBao root key"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["kms:Encrypt", "kms:Decrypt", "kms:DescribeKey"]
      Resource = aws_kms_key.openbao.arn
    }]
  })
}

# Recovery keys and root token. The "-ops" prefix is outside what External Secrets may read.
resource "aws_secretsmanager_secret" "openbao_init" {
  name                    = "${var.project_name}-ops/${var.environment}/openbao-init"
  description             = "OpenBao initialisation output for ${var.project_name}-${var.environment}"
  kms_key_id              = aws_kms_key.eks.arn
  recovery_window_in_days = var.environment == "prod" ? 30 : 0
}

output "openbao_kms_key_id" {
  value = aws_kms_key.openbao.key_id
}
