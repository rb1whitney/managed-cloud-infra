locals {
  project_prefix = var.project_prefix != "" ? var.project_prefix : "${var.project_name}-dev"
  deployer_project_roles = toset(concat([
    "roles/compute.networkAdmin",
    "roles/compute.securityAdmin",
    "roles/container.admin",
    "roles/artifactregistry.admin",
    "roles/cloudkms.admin",
    "roles/gkehub.admin",
    "roles/iam.serviceAccountAdmin",
    "roles/serviceusage.serviceUsageAdmin",
    "roles/logging.configWriter",
    "roles/monitoring.editor",
    "roles/cloudsql.admin",
    "roles/servicenetworking.networksAdmin",
    "roles/storage.admin",
  ], var.enable_cross_cloud ? ["roles/iam.workloadIdentityPoolAdmin"] : []))
  bootstrap_apis = toset([
    "cloudresourcemanager.googleapis.com",
    "serviceusage.googleapis.com",
    "iam.googleapis.com",
    "compute.googleapis.com", # creates the default node account restricted below
    "billingbudgets.googleapis.com",
    "storage.googleapis.com",
  ])
}

resource "random_id" "suffix" {
  byte_length = 3
}

resource "google_project" "dev" {
  name                = "${local.project_prefix}-${random_id.suffix.hex}"
  project_id          = "${local.project_prefix}-${random_id.suffix.hex}"
  billing_account     = var.billing_account_id
  auto_create_network = false
}

resource "google_project_service" "bootstrap" {
  for_each           = local.bootstrap_apis
  project            = google_project.dev.project_id
  service            = each.key
  disable_on_destroy = false
}

resource "google_billing_budget" "dev" {
  billing_account = var.billing_account_id
  display_name    = "${google_project.dev.project_id}-budget"

  budget_filter {
    projects = ["projects/${google_project.dev.number}"]
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = var.monthly_budget_usd
    }
  }

  threshold_rules { threshold_percent = 0.25 }
  threshold_rules { threshold_percent = 0.50 }
  threshold_rules { threshold_percent = 1.00 }

  depends_on = [google_project_service.bootstrap]
}

resource "google_storage_bucket" "tfstate" {
  name                        = "${google_project.dev.project_id}-tfstate"
  project                     = google_project.dev.project_id
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      num_newer_versions = 5
    }
    action {
      type = "Delete"
    }
  }

  depends_on = [google_project_service.bootstrap]
}

resource "google_service_account" "terraform_deployer" {
  account_id   = "terraform-deployer"
  display_name = "Terraform Platform Deployer"
  project      = google_project.dev.project_id
  depends_on   = [google_project_service.bootstrap]
}

resource "google_storage_bucket_iam_member" "deployer_state" {
  bucket = google_storage_bucket.tfstate.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.terraform_deployer.email}"
}

resource "google_project_iam_member" "deployer_roles" {
  for_each = local.deployer_project_roles
  project  = google_project.dev.project_id
  role     = each.key
  member   = "serviceAccount:${google_service_account.terraform_deployer.email}"
}

resource "google_project_iam_member" "deployer_project_iam_admin" {
  project = google_project.dev.project_id
  role    = "roles/resourcemanager.projectIamAdmin"
  member  = "serviceAccount:${google_service_account.terraform_deployer.email}"

  condition {
    title       = "delegated-workload-roles-only"
    description = "Restrict deployer IAM grants to approved least-privilege workload roles"
    expression  = <<-EOT
      api.getAttribute('iam.googleapis.com/modifiedGrantsByRole', []).hasOnly([
        'roles/secretmanager.secretAccessor',
        'roles/artifactregistry.reader',
        'roles/cloudkms.cryptoKeyEncrypterDecrypter',
        'roles/iam.workloadIdentityUser',
        'roles/cloudsql.client',
        'roles/storage.objectUser',
        'roles/logging.logWriter',
        'roles/monitoring.metricWriter',
        'roles/monitoring.viewer',
        'roles/stackdriver.resourceMetadata.writer'
      ])
    EOT
  }
}

resource "google_service_account_iam_member" "developer_impersonation" {
  service_account_id = google_service_account.terraform_deployer.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "user:${var.developer_user_email}"

  condition {
    title       = "time-bound-break-glass-impersonation"
    description = "Expire personal SA impersonation automatically; prefer CI WIF for routine applies"
    expression  = "request.time < timestamp(\"${var.impersonation_expiry_rfc3339}\")"
  }
}

resource "google_service_account_iam_member" "ci_wif_impersonation" {
  count              = var.ci_wif_principal != "" ? 1 : 0
  service_account_id = google_service_account.terraform_deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = var.ci_wif_principal
}

# GKE nodes run as the project's default account, which Google gives Editor. The narrow roles are always
# granted, so turning restrict_default_node_account off cannot leave nodes unable to pull images.
resource "google_project_iam_member" "node_roles" {
  for_each   = toset(["roles/container.defaultNodeServiceAccount", "roles/artifactregistry.reader"])
  project    = google_project.dev.project_id
  role       = each.key
  member     = "serviceAccount:${google_project.dev.number}-compute@developer.gserviceaccount.com"
  depends_on = [google_project_service.bootstrap, google_project_default_service_accounts.no_editor]

  lifecycle {
    replace_triggered_by = [terraform_data.node_account_restricted]
  }
}

# DEPRIVILEGE strips every role, these two included, so a change of the toggle has to grant them again
resource "terraform_data" "node_account_restricted" {
  input = var.restrict_default_node_account
}

resource "google_project_default_service_accounts" "no_editor" {
  count          = var.restrict_default_node_account ? 1 : 0
  project        = google_project.dev.project_id
  action         = "DEPRIVILEGE"
  restore_policy = "NONE"
  depends_on     = [google_project_service.bootstrap]
}
