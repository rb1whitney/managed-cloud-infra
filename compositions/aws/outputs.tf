output "cluster_name" {
  value = module.aws_infra.cluster_name
}

output "cluster_endpoint" {
  value = module.aws_infra.cluster_endpoint
}

output "ecr_repository_urls" {
  value = module.aws_infra.ecr_repository_urls
}

output "ssm_bastion_instance_id" {
  value = module.aws_infra.ssm_bastion_instance_id
}

output "external_secrets_role_arn" {
  value = module.aws_infra.external_secrets_role_arn
}

output "aws_lb_controller_role_arn" {
  value = module.aws_infra.aws_lb_controller_role_arn
}

output "vpc_id" {
  value = module.aws_infra.vpc_id
}

output "openbao_role_arn" {
  value = module.aws_infra.openbao_role_arn
}

output "openbao_kms_key_id" {
  value = module.aws_infra.openbao_kms_key_id
}

output "fluent_bit_role_arn" {
  value = module.aws_infra.fluent_bit_role_arn
}

output "alerts_topic_arn" {
  value = module.aws_infra.alerts_topic_arn
}

output "cross_cloud" {
  description = "Facts the other cloud and bin/xcloud_mtls.py need; null while enable_cross_cloud is off"
  value       = module.aws_infra.cross_cloud
}
