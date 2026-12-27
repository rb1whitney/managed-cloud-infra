output "cluster_name" {
  value = module.gcp_composition.cluster_name
}

output "cluster_endpoint" {
  value = module.gcp_composition.cluster_endpoint
}

output "artifact_registry_url" {
  value = module.gcp_composition.artifact_registry_url
}

output "external_secrets_wi_email" {
  value = module.gcp_composition.external_secrets_wi_email
}

output "cross_cloud" {
  description = "Facts the other cloud and bin/xcloud_mtls.py need; null while enable_cross_cloud is off"
  value       = module.gcp_composition.cross_cloud
}
