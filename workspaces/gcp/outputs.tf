output "cluster_name" {
  description = "Name of the cluster"
  value       = module.gcp_composition.cluster_name
}

output "cluster_endpoint" {
  description = "Address of the cluster API"
  value       = module.gcp_composition.cluster_endpoint
}

output "artifact_registry_url" {
  description = "Address to push and pull container images"
  value       = module.gcp_composition.artifact_registry_url
}

output "external_secrets_wi_email" {
  description = "Google service account that External Secrets uses through Workload Identity"
  value       = module.gcp_composition.external_secrets_wi_email
}

output "cross_cloud" {
  description = "Facts the other cloud and bin/xcloud_mtls.py need; null while enable_cross_cloud is off"
  value       = module.gcp_composition.cross_cloud
}

output "deployment" {
  description = "The one source of names for scripts and manifests; read it with bin/deployment.py"
  value = merge(module.gcp_composition.deployment, {
    services              = var.services
    image_tag             = var.image_tag
    app_components        = var.app_components
    platform_values_files = var.platform_values_files
    gateway_host          = var.gateway_host != "" ? var.gateway_host : "${var.project_name}-${var.environment}"
  })
}
