locals {
  gke_node_roles = toset([
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
    "roles/artifactregistry.reader",
  ])
}

resource "google_service_account" "gke_nodes" {
  account_id   = "${trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 12)), "-")}-${local.wi_env_slug}-gke-node"
  display_name = "Minimal GKE Autopilot node SA for ${var.project_name}-${var.environment}"
  project      = var.project_id
  depends_on   = [google_project_service.required]
}

resource "google_project_iam_member" "gke_nodes" {
  for_each = local.gke_node_roles
  project  = var.project_id
  role     = each.key
  member   = "serviceAccount:${google_service_account.gke_nodes.email}"
}

resource "google_container_cluster" "autopilot_cluster" {
  name     = "${var.project_name}-${var.environment}-gke"
  location = var.region
  project  = var.project_id

  # Enable Autopilot for managed nodes and cost-optimized per-pod billing
  enable_autopilot = true

  release_channel {
    channel = "REGULAR"
  }

  node_config {
    service_account = google_service_account.gke_nodes.email
  }

  security_posture_config {
    mode               = "BASIC"
    vulnerability_mode = "VULNERABILITY_BASIC"
  }

  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }

  binary_authorization {
    evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
  }

  network    = local.network_id
  subnetwork = local.subnet_id

  # Workload Identity is enabled by default in Autopilot
  # We just need to manage the cluster resource here.

  ip_allocation_policy {
    cluster_secondary_range_name  = "gke-pods"
    services_secondary_range_name = "gke-services"
  }

  deletion_protection = var.deletion_protection

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = var.enable_private_endpoint
  }

  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.master_authorized_cidrs
      content {
        cidr_block   = cidr_blocks.value.cidr_block
        display_name = cidr_blocks.value.display_name
      }
    }
  }

  database_encryption {
    state    = "ENCRYPTED"
    key_name = local.kms_key_id
  }

  depends_on = [
    google_project_service.required,
    google_kms_crypto_key_iam_member.gke_etcd,
    google_project_iam_member.gke_nodes,
  ]
}
