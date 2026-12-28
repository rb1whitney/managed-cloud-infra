output "cluster_name" {
  description = "Name of the cluster"
  value       = module.gcp_infra.cluster_name
}

output "cluster_endpoint" {
  description = "Address of the cluster API"
  value       = module.gcp_infra.cluster_endpoint
}

output "artifact_registry_url" {
  description = "Address to push and pull container images"
  value       = module.gcp_infra.artifact_registry_url
}

output "external_secrets_wi_email" {
  description = "Google service account that External Secrets uses through Workload Identity"
  value       = module.gcp_infra.external_secrets_wi_email
}

output "temporal_cloudsql_connection_name" {
  description = "Cloud SQL connection name for Temporal; null if disabled"
  value       = try(module.gcp_infra.temporal_cloudsql_connection_name, null)
}

output "temporal_cloudsql_private_ip" {
  description = "Private address of the Temporal database; null if disabled"
  value       = try(module.gcp_infra.temporal_cloudsql_private_ip, null)
}

output "temporal_artifacts_bucket_name" {
  description = "Bucket for files shared by Temporal workers; null if disabled"
  value       = try(module.gcp_infra.temporal_artifacts_bucket_name, null)
}

output "temporal_server_wi_email" {
  description = "Google service account that the Temporal server uses through Workload Identity; null if disabled"
  value       = try(module.gcp_infra.temporal_server_wi_email, null)
}

output "temporal_worker_wi_email" {
  description = "Google service account that the Temporal workers uses through Workload Identity; null if disabled"
  value       = try(module.gcp_infra.temporal_worker_wi_email, null)
}

output "cross_cloud" {
  description = "Facts the other cloud and bin/xcloud_mtls.py need; null while enable_cross_cloud is off"
  value       = module.gcp_infra.cross_cloud
}

output "deployment" {
  description = "Names the scripts and manifests need"
  value       = module.gcp_infra.deployment
}
