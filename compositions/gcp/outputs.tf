output "cluster_name" {
  value = module.gcp_infra.cluster_name
}

output "cluster_endpoint" {
  value = module.gcp_infra.cluster_endpoint
}

output "artifact_registry_url" {
  value = module.gcp_infra.artifact_registry_url
}

output "external_secrets_wi_email" {
  value = module.gcp_infra.external_secrets_wi_email
}
