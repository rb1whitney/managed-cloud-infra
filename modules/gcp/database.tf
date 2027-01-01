# PostgreSQL for cloud-boot-app. Every environment has one, so there is no switch to turn it off.

# A network has one private connection to Google's managed services, so every database on it shares these three
resource "google_compute_global_address" "managed_services" {
  name          = "${var.project_name}-${var.environment}-managed-services"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  prefix_length = 24
  network       = local.network_id
  project       = var.project_id

  depends_on = [google_project_service.required]
}

resource "google_service_networking_connection" "managed_services" {
  network                 = local.network_id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.managed_services.name]
  # Google keeps the connection in use for a while after a database is deleted, which would block destroy
  deletion_policy = "ABANDON"
}

# Note: GKE Autopilot manages node tags/service accounts; target_tags/target_service_accounts
# cannot be pinned here without node_pool_auto_config wiring. Restrict at K8s layer via NetworkPolicy.
resource "google_compute_firewall" "allow_database_egress" {
  name               = "${var.project_name}-${var.environment}-allow-database-egress"
  network            = local.network_id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 1030
  destination_ranges = ["${google_compute_global_address.managed_services.address}/${google_compute_global_address.managed_services.prefix_length}"]

  allow {
    protocol = "tcp"
    ports    = ["5432"]
  }
}

# The name of a deleted instance stays reserved for about a week, so each new one gets its own
resource "random_id" "database" {
  byte_length = 3
}

# The login "app" is created by bin/set_database_password.py, which keeps its password out of the state
resource "google_sql_database_instance" "app" {
  name                = "${var.project_name}-${var.environment}-cloud-boot-app-${random_id.database.hex}"
  database_version    = "POSTGRES_17"
  region              = var.region
  project             = var.project_id
  deletion_protection = var.database.deletion_protection

  settings {
    # From version 16 the default is ENTERPRISE_PLUS, which refuses these smaller machine types
    edition                     = "ENTERPRISE"
    tier                        = var.database.instance_type
    availability_type           = var.database.high_availability ? "REGIONAL" : "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = 10
    disk_autoresize             = true
    disk_autoresize_limit       = 50
    deletion_protection_enabled = var.database.deletion_protection

    ip_configuration {
      ipv4_enabled    = false
      private_network = local.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true

      backup_retention_settings {
        retained_backups = var.database.backup_days
      }
    }
  }

  depends_on = [google_service_networking_connection.managed_services]
}

resource "google_sql_database" "app" {
  name     = "cloud_boot_db"
  instance = google_sql_database_instance.app.name
  project  = var.project_id
}
