# Cross-cloud link, GCP side (enable_cross_cloud). One EKS service account may exchange its cluster
# token for short-lived access here, so no GCP key ever exists in AWS.

locals {
  # Shared with modules/aws/cross_cloud.tf and bin/xcloud_mtls.py
  cross_cloud_subject = "system:serviceaccount:xcloud-mtls:xcloud-mtls"
  fixed_nat_ip        = local.create_vpc && (var.reserve_nat_ip || var.enable_cross_cloud)
}

resource "google_project_service" "cross_cloud" {
  for_each           = var.enable_cross_cloud ? toset(["sts.googleapis.com", "iamcredentials.googleapis.com"]) : toset([])
  project            = var.project_id
  service            = each.key
  disable_on_destroy = false
}

# The peer's load balancer admits this address only, so it has to outlive NAT scaling
resource "google_compute_address" "cross_cloud_nat" {
  count   = local.fixed_nat_ip ? 1 : 0
  name    = "${var.project_name}-${var.environment}-nat-ip"
  region  = var.region
  project = var.project_id
}

# A deleted pool keeps its ID for 30 days: after a destroy, undelete and import it before re-enabling
resource "google_iam_workload_identity_pool" "cross_cloud" {
  count                     = var.enable_cross_cloud ? 1 : 0
  project                   = var.project_id
  workload_identity_pool_id = "cross-cloud-${var.environment}"
  description               = "Workloads of the peer EKS cluster"
  depends_on                = [google_project_service.cross_cloud]

  lifecycle {
    precondition {
      condition     = local.create_vpc || length(var.cross_cloud_egress_ips) > 0
      error_message = "With an existing network, enable_cross_cloud needs cross_cloud_egress_ips: the peer admits only those addresses."
    }
  }
}

resource "google_iam_workload_identity_pool_provider" "cross_cloud" {
  count                              = var.enable_cross_cloud ? 1 : 0
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.cross_cloud[0].workload_identity_pool_id
  workload_identity_pool_provider_id = "eks-cluster"
  attribute_mapping                  = { "google.subject" = "assertion.sub" }
  attribute_condition                = "assertion.sub == '${local.cross_cloud_subject}'"

  oidc {
    issuer_uri = var.cross_cloud_eks_issuer
  }

  lifecycle {
    precondition {
      condition     = var.cross_cloud_eks_issuer != ""
      error_message = "enable_cross_cloud needs cross_cloud_eks_issuer (output cross_cloud.oidc_issuer of the AWS workspace)."
    }
  }
}

# Reading this marker proves the access works; it is not sensitive. A bucket rather than a secret, so
# the deployer needs no right to manage every secret in the project.
resource "google_storage_bucket" "cross_cloud" {
  count                       = var.enable_cross_cloud ? 1 : 0
  project                     = var.project_id
  name                        = "${var.project_id}-cross-cloud"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
}

resource "google_storage_bucket_object" "cross_cloud" {
  count   = var.enable_cross_cloud ? 1 : 0
  bucket  = google_storage_bucket.cross_cloud[0].name
  name    = "marker"
  content = "cross-cloud-marker-gcp"
}

resource "google_storage_bucket_iam_member" "cross_cloud" {
  count  = var.enable_cross_cloud ? 1 : 0
  bucket = google_storage_bucket.cross_cloud[0].name
  role   = "roles/storage.objectViewer"
  member = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.cross_cloud[0].name}/subject/${local.cross_cloud_subject}"

  condition {
    title      = "marker-only"
    expression = "resource.name == 'projects/_/buckets/${google_storage_bucket.cross_cloud[0].name}/objects/marker'"
  }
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
