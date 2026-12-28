# Opt-in AI Temporal workload testing resources (all disabled by default).
# Every resource/module is gated by count = var.enable_temporal_* ? 1 : 0.

# -----------------------------------------------------------------------------
# 1. Managed Cloud SQL PostgreSQL 16 (enable_temporal_cloudsql)
# -----------------------------------------------------------------------------

resource "google_project_service" "temporal_sqladmin" {
  count              = var.enable_temporal_cloudsql ? 1 : 0
  project            = var.project_id
  service            = "sqladmin.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_service" "temporal_servicenetworking" {
  count              = var.enable_temporal_cloudsql ? 1 : 0
  project            = var.project_id
  service            = "servicenetworking.googleapis.com"
  disable_on_destroy = false
}

resource "google_compute_global_address" "temporal_psa_range" {
  count         = var.enable_temporal_cloudsql ? 1 : 0
  name          = "${var.project_name}-${var.environment}-temporal-psa"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  prefix_length = 24
  network       = local.network_id
  project       = var.project_id

  depends_on = [google_project_service.temporal_servicenetworking]
}

resource "google_service_networking_connection" "temporal_psa" {
  count                   = var.enable_temporal_cloudsql ? 1 : 0
  network                 = local.network_id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.temporal_psa_range[0].name]

  depends_on = [google_project_service.temporal_servicenetworking]
}

resource "google_sql_database_instance" "temporal" {
  count               = var.enable_temporal_cloudsql ? 1 : 0
  name                = "${var.project_name}-${var.environment}-temporal-pg"
  database_version    = "POSTGRES_16"
  region              = var.region
  project             = var.project_id
  deletion_protection = var.environment == "prod"

  settings {
    tier                  = "db-custom-2-7680"
    availability_type     = var.environment == "prod" ? "REGIONAL" : "ZONAL"
    disk_type             = "PD_SSD"
    disk_size             = 20
    disk_autoresize       = true
    disk_autoresize_limit = 50

    ip_configuration {
      ipv4_enabled    = false
      private_network = local.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }
  }

  depends_on = [
    google_project_service.temporal_sqladmin,
    google_service_networking_connection.temporal_psa,
  ]
}

resource "google_sql_database" "temporal" {
  count    = var.enable_temporal_cloudsql ? 1 : 0
  name     = "temporal"
  instance = google_sql_database_instance.temporal[0].name
  project  = var.project_id
}

resource "google_sql_database" "temporal_visibility" {
  count    = var.enable_temporal_cloudsql ? 1 : 0
  name     = "temporal_visibility"
  instance = google_sql_database_instance.temporal[0].name
  project  = var.project_id
}

module "wi_temporal_server" {
  count               = var.enable_temporal_cloudsql ? 1 : 0
  source              = "./workload_identity"
  service_account_id  = "${trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 10)), "-")}-${local.wi_env_slug}-temp-srv-wi"
  project_id          = var.project_id
  namespace           = "temporal"
  k8s_service_account = "temporal-server"
  depends_on          = [google_container_cluster.autopilot_cluster]
}

resource "google_project_iam_member" "temporal_server_cloudsql" {
  count   = var.enable_temporal_cloudsql ? 1 : 0
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${module.wi_temporal_server[0].email}"
}

# Note: GKE Autopilot manages node tags/service accounts; target_tags/target_service_accounts
# cannot be pinned here without node_pool_auto_config wiring. Restrict at K8s layer via NetworkPolicy.
resource "google_compute_firewall" "allow_temporal_cloudsql_egress" {
  count              = var.enable_temporal_cloudsql ? 1 : 0
  name               = "${var.project_name}-${var.environment}-allow-temporal-cloudsql-egress"
  network            = local.network_id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 1030
  destination_ranges = ["${google_compute_global_address.temporal_psa_range[0].address}/${google_compute_global_address.temporal_psa_range[0].prefix_length}"]

  allow {
    protocol = "tcp"
    ports    = ["5432"]
  }
}

# -----------------------------------------------------------------------------
# 2. Artifacts GCS Bucket (enable_temporal_artifacts_bucket)
# -----------------------------------------------------------------------------

resource "google_storage_bucket" "temporal_artifacts" {
  count = var.enable_temporal_artifacts_bucket ? 1 : 0
  # Keep name <= 63 chars (GCP project ID max 30 + "-temporal-artifacts" 19 = 49).
  name                        = "${var.project_id}-temporal-artifacts"
  location                    = var.region
  project                     = var.project_id
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = var.environment != "prod"

  lifecycle_rule {
    condition {
      age = 7
    }
    action {
      type = "Delete"
    }
  }
}

module "wi_temporal_worker" {
  count               = var.enable_temporal_artifacts_bucket ? 1 : 0
  source              = "./workload_identity"
  service_account_id  = "${trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 10)), "-")}-${local.wi_env_slug}-temp-wrk-wi"
  project_id          = var.project_id
  namespace           = "temporal"
  k8s_service_account = "temporal-worker"
  depends_on          = [google_container_cluster.autopilot_cluster]
}

resource "google_storage_bucket_iam_member" "temporal_worker_artifacts" {
  count  = var.enable_temporal_artifacts_bucket ? 1 : 0
  bucket = google_storage_bucket.temporal_artifacts[0].name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${module.wi_temporal_worker[0].email}"
}

# -----------------------------------------------------------------------------
# 3. Outbound HTTPS (the image allowlist lives in workspaces/gcp-bootstrap)
# -----------------------------------------------------------------------------

# Permit outbound HTTPS via Cloud NAT for external registry pulls (e.g. docker.io/temporalio/*)
# and the cross-cloud peer,
# while preserving vpc.tf deny_all_egress for default-off deployments.
# Note: GKE Autopilot manages node tags/service accounts; target_tags/target_service_accounts
# cannot be pinned here without node_pool_auto_config wiring. Restrict at K8s layer via NetworkPolicy.
resource "google_compute_firewall" "allow_https_egress" {
  count              = var.enable_temporal_binauthz_allowlist || var.enable_cross_cloud ? 1 : 0
  name               = "${var.project_name}-${var.environment}-allow-https-egress"
  network            = local.network_id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 1040
  destination_ranges = ["0.0.0.0/0"]

  allow {
    protocol = "tcp"
    ports    = ["443"]
  }

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# -----------------------------------------------------------------------------
# 4. Cloud Monitoring Stress Dashboard (enable_temporal_observability)
# -----------------------------------------------------------------------------

resource "google_monitoring_dashboard" "temporal_stress" {
  count   = var.enable_temporal_observability ? 1 : 0
  project = var.project_id
  dashboard_json = jsonencode({
    displayName = "${var.project_name}-${var.environment} temporal-stress-overview"
    gridLayout = {
      columns = 2
      widgets = [
        {
          title = "Temporal Namespace Pod CPU Usage"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"kubernetes.io/container/cpu/core_usage_time\" resource.type=\"k8s_container\" resource.labels.namespace_name=\"temporal\""
                }
              }
            }]
          }
        },
        {
          title = "Temporal Namespace Pod Memory Used"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"kubernetes.io/container/memory/used_bytes\" resource.type=\"k8s_container\" resource.labels.namespace_name=\"temporal\""
                }
              }
            }]
          }
        },
        {
          title = "Temporal Namespace OOM Events"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.k8s_oom_events.name}\" resource.type=\"k8s_pod\" resource.labels.namespace_name=\"temporal\""
                }
              }
            }]
          }
        },
        {
          title = "Temporal GMP Metrics (prometheus.googleapis.com/service_requests/counter)"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"prometheus.googleapis.com/service_requests/counter\" resource.type=\"prometheus_target\""
                }
              }
            }]
          }
        }
      ]
    }
  })

  depends_on = [google_project_service.required]
}

# The policy moved to workspaces/gcp-bootstrap: a project has one, however many clusters it has. Terraform
# forgets the old one instead of resetting it, because a reset allows every image.
removed {
  from = google_binary_authorization_policy.temporal_allowlist
  lifecycle {
    destroy = false
  }
}

removed {
  from = google_binary_authorization_policy.image_allowlist
  lifecycle {
    destroy = false
  }
}
