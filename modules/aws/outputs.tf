output "alerts_topic_arn" {
  description = "SNS topic that receives the CloudWatch alarms"
  value       = aws_sns_topic.alerts.arn
}

output "aws_lb_controller_role_arn" {
  description = "IAM role that the AWS Load Balancer Controller assumes through its service account"
  value       = module.irsa_aws_lb_controller.role_arn
}

output "cert_manager_role_arn" {
  description = "IAM role that cert-manager assumes through its service account"
  value       = module.irsa_cert_manager.role_arn
}

output "cluster_autoscaler_role_arn" {
  description = "IAM role that the Cluster Autoscaler assumes through its service account"
  value       = module.irsa_cluster_autoscaler.role_arn
}

output "cluster_ca_certificate" {
  description = "CA certificate of the cluster API, base64 encoded"
  value       = aws_eks_cluster.main.certificate_authority[0].data
  sensitive   = true
}

output "cluster_endpoint" {
  description = "Address of the cluster API"
  value       = aws_eks_cluster.main.endpoint
}

output "cluster_name" {
  description = "Name of the cluster"
  value       = aws_eks_cluster.main.name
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

output "crossplane_role_arn" {
  description = "IAM role that Crossplane assumes through its service account"
  value       = module.irsa_crossplane.role_arn
}

output "ecr_repository_urls" {
  description = "ECR repository URL of each service"
  value       = { for k, r in aws_ecr_repository.services : k => r.repository_url }
}

output "external_dns_role_arn" {
  description = "IAM role that ExternalDNS assumes through its service account"
  value       = module.irsa_external_dns.role_arn
}

output "external_secrets_role_arn" {
  description = "IAM role that External Secrets assumes through its service account"
  value       = module.irsa_external_secrets.role_arn
}

output "fluent_bit_role_arn" {
  description = "IAM role that Fluent Bit assumes through its service account"
  value       = module.irsa_fluent_bit.role_arn
}

output "kms_key_arn" {
  description = "KMS key that encrypts the EKS secrets"
  value       = aws_kms_key.eks.arn
}

output "oidc_provider_arn" {
  description = "IAM OIDC provider of the cluster"
  value       = aws_iam_openid_connect_provider.eks.arn
}

output "oidc_provider_url" {
  description = "Issuer URL of the cluster's OIDC provider"
  value       = aws_iam_openid_connect_provider.eks.url
}

output "openbao_kms_key_id" {
  description = "KMS key that unseals OpenBao"
  value       = aws_kms_key.openbao.key_id
}

output "openbao_role_arn" {
  description = "IAM role that OpenBao assumes through its service account"
  value       = module.irsa_openbao.role_arn
}

output "secrets_manager_arns" {
  description = "Secrets Manager secret ARN of each service"
  value       = { for k, s in aws_secretsmanager_secret.services : k => s.arn }
}

output "ssm_bastion_instance_id" {
  description = "Instance ID of the bastion; empty if there is none"
  value       = var.enable_ssm_bastion ? aws_instance.ssm_bastion[0].id : ""
}

output "trivy_operator_role_arn" {
  description = "IAM role that the Trivy operator assumes through its service account"
  value       = module.irsa_trivy_operator.role_arn
}

output "vpc_id" {
  description = "VPC this configuration created; empty if it uses an existing one"
  value       = local.create_vpc ? aws_vpc.main[0].id : ""
}

output "deployment" {
  description = "Every name the scripts and manifests need, so that none of them builds one itself (bin/deployment.py)"
  value = {
    cloud                      = "aws"
    account_id                 = data.aws_caller_identity.current.account_id
    project_name               = var.project_name
    environment                = var.environment
    region                     = data.aws_region.current.name
    cluster_name               = aws_eks_cluster.main.name
    vpc_id                     = local.create_vpc ? aws_vpc.main[0].id : ""
    registry                   = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${data.aws_region.current.name}.amazonaws.com/${local.name}"
    store_prefix               = "${var.project_name}/${var.environment}"
    openbao_init_secret        = aws_secretsmanager_secret.openbao_init.name
    openbao_kms_key_id         = aws_kms_key.openbao.key_id
    log_group                  = aws_cloudwatch_log_group.application.name
    database_host              = aws_db_instance.app.address
    database_cidr              = local.database_cidr
    database_instance          = aws_db_instance.app.identifier
    aws_lb_controller_role_arn = module.irsa_aws_lb_controller.role_arn
    external_secrets_role_arn  = module.irsa_external_secrets.role_arn
    fluent_bit_role_arn        = module.irsa_fluent_bit.role_arn
    openbao_role_arn           = module.irsa_openbao.role_arn
    trivy_operator_role_arn    = module.irsa_trivy_operator.role_arn
  }
}
