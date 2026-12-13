# IRSA Roles for Foundation Components

# 0. AWS VPC CNI (Dedicated IRSA instead of node IAM role)
module "irsa_vpc_cni" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-vpc-cni-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "kube-system"
  service_account   = "aws-node"

  policy_arns = [
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  ]
}

# 1. External Secrets Operator (Access to KMS for OpenBao/Vault)
module "irsa_external_secrets" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-external-secrets-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "external-secrets"
  service_account   = "external-secrets"

  # Policy for KMS + AWS Secrets Manager access
  policy_arns = [
    aws_iam_policy.kms_access.arn,
    aws_iam_policy.secrets_manager_read.arn
  ]
}

# 2. Cert-Manager (Access to Route53 for DNS-01)
module "irsa_cert_manager" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-cert-manager-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "cert-manager"
  service_account   = "cert-manager"

  policy_arns = [
    aws_iam_policy.route53_access.arn
  ]
}

# 3. AWS Load Balancer Controller
module "irsa_aws_lb_controller" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-aws-lb-controller-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "kube-system"
  service_account   = "aws-load-balancer-controller"

  policy_arns = [
    aws_iam_policy.aws_lb_controller.arn
  ]
}

# 4. Crossplane (Scoped RDS/S3 access by project/environment prefix)
resource "aws_iam_policy" "crossplane_scoped" {
  name        = "${var.project_name}-${var.environment}-crossplane-scoped"
  description = "Least-privilege Crossplane access to project-scoped RDS and S3"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket", "s3:CreateBucket", "s3:PutBucketEncryption"]
        Effect = "Allow"
        Resource = [
          "arn:aws:s3:::${var.project_name}-${var.environment}-*",
          "arn:aws:s3:::${var.project_name}-${var.environment}-*/*"
        ]
      },
      {
        Action   = ["rds:DescribeDBInstances", "rds:CreateDBInstance", "rds:ModifyDBInstance", "rds:DeleteDBInstance", "rds:AddTagsToResource"]
        Effect   = "Allow"
        Resource = "arn:aws:rds:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:db:${var.project_name}-${var.environment}-*"
      }
    ]
  })
}

module "irsa_crossplane" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-crossplane-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "crossplane-system"
  service_account   = "crossplane"

  policy_arns = [
    aws_iam_policy.crossplane_scoped.arn
  ]
}

# 5. OpenBao (Access to KMS for auto-unseal)
module "irsa_openbao" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-openbao-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "openbao"
  service_account   = "openbao"

  policy_arns = [
    aws_iam_policy.openbao_unseal.arn
  ]
}

# 6. ExternalDNS (Access to Route53)
module "irsa_external_dns" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-external-dns-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "kube-system"
  service_account   = "external-dns"

  policy_arns = [
    aws_iam_policy.route53_access.arn
  ]
}

# 7. Cluster Autoscaler
module "irsa_cluster_autoscaler" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-cluster-autoscaler-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "kube-system"
  service_account   = "cluster-autoscaler"

  policy_arns = [
    aws_iam_policy.cluster_autoscaler.arn
  ]
}

# Policies
resource "aws_iam_policy" "cluster_autoscaler" {
  name        = "${var.project_name}-${var.environment}-cluster-autoscaler"
  description = "Policy for EKS Cluster Autoscaler"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "autoscaling:DescribeAutoScalingGroups",
          "autoscaling:DescribeAutoScalingInstances",
          "autoscaling:DescribeLaunchConfigurations",
          "autoscaling:DescribeTags",
          "ec2:DescribeLaunchTemplateVersions"
        ]
        Effect   = "Allow"
        Resource = "*"
      },
      {
        Action = [
          "autoscaling:SetDesiredCapacity",
          "autoscaling:TerminateInstanceInAutoScalingGroup"
        ]
        Effect   = "Allow"
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/k8s.io/cluster-autoscaler/enabled"                                   = "true"
            "aws:ResourceTag/k8s.io/cluster-autoscaler/${var.project_name}-${var.environment}" = "owned"
          }
        }
      }
    ]
  })
}

resource "aws_iam_policy" "aws_lb_controller" {
  name        = "${var.project_name}-${var.environment}-aws-lb-controller"
  description = "Upstream AWS Load Balancer Controller policy (v3.7.0)"
  policy      = file("${path.module}/policies/aws_lb_controller_iam_policy.json")
}

resource "aws_iam_policy" "secrets_manager_read" {
  name        = "${var.project_name}-${var.environment}-secrets-manager-read"
  description = "Least-privilege read access to AWS Secrets Manager for ESO"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Effect   = "Allow"
        Resource = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${var.project_name}/${var.environment}/*"
      }
    ]
  })
}

resource "aws_iam_policy" "kms_access" {
  name        = "${var.project_name}-${var.environment}-kms-access"
  description = "Policy for KMS access"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey"
        ]
        Effect   = "Allow"
        Resource = aws_kms_key.eks.arn
      }
    ]
  })
}

resource "aws_iam_policy" "route53_access" {
  name        = "${var.project_name}-${var.environment}-route53-access"
  description = "Policy for Route53 DNS-01 challenges"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Action   = "route53:GetChange"
          Effect   = "Allow"
          Resource = "arn:aws:route53:::change/*"
        },
        {
          Action   = "route53:ListHostedZonesByName"
          Effect   = "Allow"
          Resource = "*"
        }
      ],
      var.route53_hosted_zone_id != "" ? [
        {
          Action = [
            "route53:ChangeResourceRecordSets",
            "route53:ListResourceRecordSets"
          ]
          Effect   = "Allow"
          Resource = "arn:aws:route53:::hostedzone/${var.route53_hosted_zone_id}"
        }
      ] : []
    )
  })
}

# Outputs for K8s annotations

# 9. Trivy Operator (Least-privilege ECR read-only image scanning; zero paid AWS Inspector)
resource "aws_iam_policy" "trivy_ecr_readonly" {
  name        = "${var.project_name}-${var.environment}-trivy-ecr-readonly"
  description = "Least-privilege ECR pull permissions for trivy-operator image scanning"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage"
        ]
        Resource = "arn:aws:ecr:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:repository/${var.project_name}-${var.environment}/*"
      }
    ]
  })
}

module "irsa_trivy_operator" {
  source            = "./irsa"
  role_name         = "${var.project_name}-${var.environment}-trivy-operator-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "trivy-system"
  service_account   = "trivy-operator"

  policy_arns = [
    aws_iam_policy.trivy_ecr_readonly.arn
  ]
}

output "trivy_operator_role_arn" {
  value = module.irsa_trivy_operator.role_arn
}

output "external_secrets_role_arn" {
  value = module.irsa_external_secrets.role_arn
}

output "cert_manager_role_arn" {
  value = module.irsa_cert_manager.role_arn
}

output "aws_lb_controller_role_arn" {
  value = module.irsa_aws_lb_controller.role_arn
}

output "crossplane_role_arn" {
  value = module.irsa_crossplane.role_arn
}

output "openbao_role_arn" {
  value = module.irsa_openbao.role_arn
}

output "external_dns_role_arn" {
  value = module.irsa_external_dns.role_arn
}

output "cluster_autoscaler_role_arn" {
  value = module.irsa_cluster_autoscaler.role_arn
}

output "kms_key_arn" {
  value = aws_kms_key.eks.arn
}
