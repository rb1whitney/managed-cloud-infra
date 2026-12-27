locals {
  create_vpc = var.network_id == ""
  network_id = local.create_vpc ? google_compute_network.main[0].id : var.network_id
  subnet_id  = local.create_vpc ? google_compute_subnetwork.main[0].id : var.subnetwork_id
  create_kms = var.kms_key_id == ""
  kms_key_id = local.create_kms ? google_kms_crypto_key.gke[0].id : var.kms_key_id
}

resource "google_compute_network" "main" {
  count                   = local.create_vpc ? 1 : 0
  name                    = "${var.project_name}-${var.environment}-vpc"
  auto_create_subnetworks = false
  project                 = var.project_id
}

resource "google_compute_subnetwork" "main" {
  count                    = local.create_vpc ? 1 : 0
  name                     = "${var.project_name}-${var.environment}-subnet"
  ip_cidr_range            = var.subnet_cidr
  region                   = var.region
  network                  = google_compute_network.main[0].id
  project                  = var.project_id
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "gke-pods"
    ip_cidr_range = var.pod_cidr
  }

  secondary_ip_range {
    range_name    = "gke-services"
    ip_cidr_range = var.service_cidr
  }

  log_config {
    aggregation_interval = "INTERVAL_5_SEC"
    flow_sampling        = var.environment == "prod" ? 0.5 : 0.05
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_router" "main" {
  count   = local.create_vpc ? 1 : 0
  name    = "${var.project_name}-${var.environment}-router"
  region  = var.region
  network = google_compute_network.main[0].id
  project = var.project_id
}

resource "google_compute_router_nat" "main" {
  count                              = local.create_vpc ? 1 : 0
  name                               = "${var.project_name}-${var.environment}-nat"
  router                             = google_compute_router.main[0].name
  region                             = var.region
  project                            = var.project_id
  nat_ip_allocate_option             = var.enable_cross_cloud ? "MANUAL_ONLY" : "AUTO_ONLY"
  nat_ips                            = google_compute_address.cross_cloud_nat[*].self_link
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
  enable_dynamic_port_allocation     = true
  min_ports_per_vm                   = 64

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

resource "google_compute_firewall" "deny_all_egress" {
  count              = local.create_vpc ? 1 : 0
  name               = "${var.project_name}-${var.environment}-deny-all-egress"
  network            = google_compute_network.main[0].id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 65534
  destination_ranges = ["0.0.0.0/0"]

  deny {
    protocol = "all"
  }

  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_firewall" "allow_internal_egress" {
  count              = local.create_vpc ? 1 : 0
  name               = "${var.project_name}-${var.environment}-allow-internal-egress"
  network            = google_compute_network.main[0].id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 1000
  destination_ranges = [var.subnet_cidr, var.pod_cidr, var.service_cidr]

  allow {
    protocol = "all"
  }
}

resource "google_compute_firewall" "allow_private_google_apis_egress" {
  count              = local.create_vpc ? 1 : 0
  name               = "${var.project_name}-${var.environment}-allow-google-apis-egress"
  network            = google_compute_network.main[0].id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 1010
  destination_ranges = ["199.36.153.8/30", "199.36.153.4/30"]

  allow {
    protocol = "tcp"
    ports    = ["443"]
  }
}

resource "google_compute_firewall" "allow_gcp_metadata_egress" {
  count              = local.create_vpc ? 1 : 0
  name               = "${var.project_name}-${var.environment}-allow-metadata-egress"
  network            = google_compute_network.main[0].id
  project            = var.project_id
  direction          = "EGRESS"
  priority           = 1020
  destination_ranges = ["169.254.169.254/32"]

  allow {
    protocol = "tcp"
    ports    = ["53", "80", "443"]
  }

  allow {
    protocol = "udp"
    ports    = ["53"]
  }
}

resource "google_kms_key_ring" "gke" {
  count      = local.create_kms ? 1 : 0
  name       = "${var.project_name}-${var.environment}-keyring"
  location   = var.region
  project    = var.project_id
  depends_on = [google_project_service.required]
}

resource "google_kms_crypto_key" "gke" {
  count           = local.create_kms ? 1 : 0
  name            = "${var.project_name}-${var.environment}-gke-key"
  key_ring        = google_kms_key_ring.gke[0].id
  rotation_period = "7776000s"
}

resource "google_kms_crypto_key_iam_member" "gke_etcd" {
  count         = local.create_kms ? 1 : 0
  crypto_key_id = google_kms_crypto_key.gke[0].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_project_service_identity.container.email}"
}

resource "google_kms_crypto_key" "openbao" {
  count           = local.create_kms ? 1 : 0
  name            = "${var.project_name}-${var.environment}-openbao-key"
  key_ring        = google_kms_key_ring.gke[0].id
  rotation_period = "7776000s"
}
