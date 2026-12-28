# Cross-cloud link, AWS side (enable_cross_cloud). One GKE service account may exchange its cluster
# token for a short-lived role here, so no AWS key ever exists in GCP.

locals {
  # Shared with modules/gcp/cross_cloud.tf and bin/xcloud_mtls.py
  cross_cloud_name = "xcloud-mtls"
}

resource "aws_iam_openid_connect_provider" "gke" {
  count          = var.enable_cross_cloud ? 1 : 0
  url            = var.cross_cloud_gke_issuer
  client_id_list = ["sts.amazonaws.com"]

  lifecycle {
    precondition {
      condition     = var.cross_cloud_gke_issuer != ""
      error_message = "enable_cross_cloud needs cross_cloud_gke_issuer (output cross_cloud.oidc_issuer of the GCP workspace)."
    }
  }
}

module "irsa_cross_cloud" {
  count             = var.enable_cross_cloud ? 1 : 0
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-cross-cloud"
  oidc_provider_arn = aws_iam_openid_connect_provider.gke[0].arn
  oidc_provider_url = var.cross_cloud_gke_issuer
  namespace         = local.cross_cloud_name
  service_account   = local.cross_cloud_name
  policy_arns       = [aws_iam_policy.cross_cloud[0].arn]
}

# Reading this marker proves the access works; it is not sensitive
resource "aws_secretsmanager_secret" "cross_cloud" {
  count                   = var.enable_cross_cloud ? 1 : 0
  name                    = "${var.project_name}/${var.environment}/cross-cloud"
  description             = "Marker the peer cloud reads to prove cross-account access"
  kms_key_id              = aws_kms_key.eks.arn
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "cross_cloud" {
  count     = var.enable_cross_cloud ? 1 : 0
  secret_id = aws_secretsmanager_secret.cross_cloud[0].id
  # Public test value, not a credential. Never set a real secret here: it would end up in git and in Terraform state.
  secret_string = "cross-cloud-marker-aws"
}

resource "aws_iam_policy" "cross_cloud" {
  count       = var.enable_cross_cloud ? 1 : 0
  name        = "${var.project_name}-${var.environment}-cross-cloud"
  description = "Read the cross-cloud marker secret and nothing else"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_secretsmanager_secret.cross_cloud[0].arn
      },
      {
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = aws_kms_key.eks.arn
        Condition = {
          StringEquals = {
            "kms:EncryptionContext:SecretARN" = aws_secretsmanager_secret.cross_cloud[0].arn
            "kms:ViaService"                  = "secretsmanager.${data.aws_region.cross_cloud.name}.amazonaws.com"
          }
        }
      },
    ]
  })
}

output "cross_cloud" {
  description = "What the GCP side and the cross-cloud test need to know about this account"
  value = var.enable_cross_cloud ? {
    region      = data.aws_region.cross_cloud.name
    oidc_issuer = aws_eks_cluster.main.identity[0].oidc[0].issuer
    egress_ips  = aws_eip.nat[*].public_ip
    role_arn    = module.irsa_cross_cloud[0].role_arn
    secret      = aws_secretsmanager_secret.cross_cloud[0].name
    # Exists in this account but is not granted: reading it must fail
    forbidden_secret = "${var.project_name}/${var.environment}/edge-gateway"
  } : null
}

data "aws_region" "cross_cloud" {}
