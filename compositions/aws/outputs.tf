output "cluster_name" {
  description = "Name of the cluster"
  value       = module.aws_infra.cluster_name
}

output "cluster_endpoint" {
  description = "Address of the cluster API"
  value       = module.aws_infra.cluster_endpoint
}

output "ecr_repository_urls" {
  description = "ECR repository URL of each service"
  value       = module.aws_infra.ecr_repository_urls
}

output "ssm_bastion_instance_id" {
  description = "Instance ID of the bastion; empty if there is none"
  value       = module.aws_infra.ssm_bastion_instance_id
}

output "external_secrets_role_arn" {
  description = "IAM role that External Secrets assumes through its service account"
  value       = module.aws_infra.external_secrets_role_arn
}

output "aws_lb_controller_role_arn" {
  description = "IAM role that the AWS Load Balancer Controller assumes through its service account"
  value       = module.aws_infra.aws_lb_controller_role_arn
}

output "vpc_id" {
  description = "VPC this configuration created; empty if it uses an existing one"
  value       = module.aws_infra.vpc_id
}

output "openbao_role_arn" {
  description = "IAM role that OpenBao assumes through its service account"
  value       = module.aws_infra.openbao_role_arn
}

output "openbao_kms_key_id" {
  description = "KMS key that unseals OpenBao"
  value       = module.aws_infra.openbao_kms_key_id
}

output "fluent_bit_role_arn" {
  description = "IAM role that Fluent Bit assumes through its service account"
  value       = module.aws_infra.fluent_bit_role_arn
}

output "alerts_topic_arn" {
  description = "SNS topic that receives the CloudWatch alarms"
  value       = module.aws_infra.alerts_topic_arn
}

output "cross_cloud" {
  description = "Facts the other cloud and bin/xcloud_mtls.py need; null while enable_cross_cloud is off"
  value       = module.aws_infra.cross_cloud
}

output "deployment" {
  description = "Names the scripts and manifests need"
  value       = module.aws_infra.deployment
}
