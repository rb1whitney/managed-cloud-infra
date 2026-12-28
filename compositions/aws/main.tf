module "aws_infra" {
  source                       = "../../modules/aws"
  project_name                 = var.project_name
  environment                  = var.environment
  vpc_cidr                     = var.vpc_cidr
  subnet_ids                   = var.subnet_ids
  private_subnet_ids           = var.private_subnet_ids
  kubernetes_version           = var.kubernetes_version
  eks_endpoint_public_access   = var.eks_endpoint_public_access
  enable_ssm_bastion           = var.enable_ssm_bastion
  cluster_size                 = var.cluster_size
  eks_endpoint_public_cidrs    = var.eks_endpoint_public_cidrs
  single_nat_gateway           = var.single_nat_gateway
  capacity_type                = var.capacity_type
  cluster_log_types            = var.cluster_log_types
  log_retention_days           = var.log_retention_days
  notification_email           = var.notification_email
  flow_log_traffic_type        = var.flow_log_traffic_type
  enable_guardduty_eks_runtime = var.enable_guardduty_eks_runtime
  enable_account_baseline      = var.enable_account_baseline
  enable_s3_account_block      = var.enable_s3_account_block
  allow_audit_log_deletion     = var.allow_audit_log_deletion
  enable_cross_cloud           = var.enable_cross_cloud
  cross_cloud_gke_issuer       = var.cross_cloud_gke_issuer
}

module "kubernetes_addons" {
  count  = var.enable_kubernetes_addons ? 1 : 0
  source = "../../modules/common/kubernetes-addons"

  cluster_name = module.aws_infra.cluster_name
  environment  = var.environment
  domain       = var.domain

  irsa_arns = {
    externalSecretsRoleArn   = module.aws_infra.external_secrets_role_arn
    certManagerRoleArn       = module.aws_infra.cert_manager_role_arn
    awsLbControllerRoleArn   = module.aws_infra.aws_lb_controller_role_arn
    crossplaneRoleArn        = module.aws_infra.crossplane_role_arn
    openbaoRoleArn           = module.aws_infra.openbao_role_arn
    externalDnsRoleArn       = module.aws_infra.external_dns_role_arn
    clusterAutoscalerRoleArn = module.aws_infra.cluster_autoscaler_role_arn
    trivyOperatorRoleArn     = module.aws_infra.trivy_operator_role_arn
    kmsKeyArn                = module.aws_infra.kms_key_arn
  }

  depends_on = [module.aws_infra]
}
