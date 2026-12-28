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

output "temporal_cloudsql_connection_name" {
  value = try(module.gcp_infra.temporal_cloudsql_connection_name, null)
}

output "temporal_cloudsql_private_ip" {
  value = try(module.gcp_infra.temporal_cloudsql_private_ip, null)
}

output "temporal_artifacts_bucket_name" {
  value = try(module.gcp_infra.temporal_artifacts_bucket_name, null)
}

output "temporal_server_wi_email" {
  value = try(module.gcp_infra.temporal_server_wi_email, null)
}

output "temporal_worker_wi_email" {
  value = try(module.gcp_infra.temporal_worker_wi_email, null)
}

output "cross_cloud" {
  description = "Facts the other cloud and bin/xcloud_mtls.py need; null while enable_cross_cloud is off"
  value       = module.gcp_infra.cross_cloud
}
