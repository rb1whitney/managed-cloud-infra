output "cluster_name" {
  value = google_container_cluster.autopilot_cluster.name
}

output "cluster_endpoint" {
  value = google_container_cluster.autopilot_cluster.endpoint
}

output "cluster_ca_certificate" {
  value     = google_container_cluster.autopilot_cluster.master_auth[0].cluster_ca_certificate
  sensitive = true
}

output "temporal_cloudsql_connection_name" {
  value = try(google_sql_database_instance.temporal[0].connection_name, null)
}

output "temporal_cloudsql_private_ip" {
  value = try(google_sql_database_instance.temporal[0].private_ip_address, null)
}

output "temporal_artifacts_bucket_name" {
  value = try(google_storage_bucket.temporal_artifacts[0].name, null)
}

output "temporal_server_wi_email" {
  value = try(module.wi_temporal_server[0].email, null)
}

output "temporal_worker_wi_email" {
  value = try(module.wi_temporal_worker[0].email, null)
}
