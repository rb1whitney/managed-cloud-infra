# Migrated from multi-cloud-container: EKS Blueprints Addons & Karpenter Auto-Scaling
variable "enable_karpenter" {
  type        = bool
  default     = false
  description = "Enable Karpenter via EKS Blueprints Addons (disable during private-EKS bootstrap; enable post-SSM tunnel)"
}

module "eks_blueprints_karpenter" {
  count   = var.enable_karpenter ? 1 : 0
  source  = "aws-ia/eks-blueprints-addons/aws"
  version = "~> 1.0"

  cluster_name      = aws_eks_cluster.main.name
  cluster_endpoint  = aws_eks_cluster.main.endpoint
  cluster_version   = aws_eks_cluster.main.version
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn

  enable_karpenter        = true
  enable_cert_manager     = false
  enable_external_secrets = false
}
