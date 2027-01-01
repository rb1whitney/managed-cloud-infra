output "artifact_registry_url" {
  description = "Address to push and pull container images"
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}"
}

output "cluster_ca_certificate" {
  description = "CA certificate of the cluster API, base64 encoded"
  value       = google_container_cluster.autopilot_cluster.master_auth[0].cluster_ca_certificate
  sensitive   = true
}

output "cluster_endpoint" {
  description = "Address of the cluster API"
  value       = google_container_cluster.autopilot_cluster.endpoint
}

output "cluster_name" {
  description = "Name of the cluster"
  value       = google_container_cluster.autopilot_cluster.name
}

output "cross_cloud" {
  description = "What the AWS side and the cross-cloud test need to know about this project"
  value = var.enable_cross_cloud ? {
    project_id  = var.project_id
    oidc_issuer = "https://container.googleapis.com/v1/projects/${var.project_id}/locations/${var.region}/clusters/${google_container_cluster.autopilot_cluster.name}"
    egress_ips  = local.create_vpc ? google_compute_address.cross_cloud_nat[*].address : var.cross_cloud_egress_ips
    provider    = google_iam_workload_identity_pool_provider.cross_cloud[0].name
    bucket      = google_storage_bucket.cross_cloud[0].name
    # Exists in this project but is not granted: reading it must fail
    forbidden_secret = "${var.project_name}-${var.environment}-edge-gateway"
  } : null
}

output "external_secrets_wi_email" {
  description = "Google service account that External Secrets uses through Workload Identity"
  value       = module.wi_external_secrets.email
}

output "openbao_wi_email" {
  description = "Google service account that OpenBao uses through Workload Identity"
  value       = module.wi_openbao.email
}

output "temporal_artifacts_bucket_name" {
  description = "Bucket for files shared by Temporal workers; null if disabled"
  value       = try(google_storage_bucket.temporal_artifacts[0].name, null)
}

output "temporal_cloudsql_connection_name" {
  description = "Cloud SQL connection name for Temporal; null if disabled"
  value       = try(google_sql_database_instance.temporal[0].connection_name, null)
}

output "temporal_cloudsql_private_ip" {
  description = "Private address of the Temporal database; null if disabled"
  value       = try(google_sql_database_instance.temporal[0].private_ip_address, null)
}

output "temporal_server_wi_email" {
  description = "Google service account that the Temporal server uses through Workload Identity; null if disabled"
  value       = try(module.wi_temporal_server[0].email, null)
}

output "temporal_worker_wi_email" {
  description = "Google service account that the Temporal workers uses through Workload Identity; null if disabled"
  value       = try(module.wi_temporal_worker[0].email, null)
}

output "trivy_operator_wi_email" {
  description = "Google service account that the Trivy operator uses through Workload Identity"
  value       = module.wi_trivy_operator.email
}

output "deployment" {
  description = "Every name the scripts and manifests need, so that none of them builds one itself (bin/deployment.py)"
  value = {
    cloud                  = "gcp"
    project_id             = var.project_id
    project_name           = var.project_name
    environment            = var.environment
    region                 = var.region
    cluster_name           = google_container_cluster.autopilot_cluster.name
    network_name           = local.create_vpc ? google_compute_network.main[0].name : ""
    registry               = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}"
    store_prefix           = "${var.project_name}-${var.environment}"
    trust_domain           = "${var.project_id}.svc.id.goog"
    external_secrets_email = module.wi_external_secrets.email
    database_host          = google_sql_database_instance.app.private_ip_address
    database_cidr          = "${google_sql_database_instance.app.private_ip_address}/32"
    database_instance      = google_sql_database_instance.app.name
  }
}
