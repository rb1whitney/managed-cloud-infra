# Workload Identity Roles for Foundation Components
locals {
  wi_env_slug = trim(substr(lower(replace(var.environment, "/[^a-z0-9-]/", "-")), 0, 6), "-")
}

# 1. OpenBao (Access to dedicated KMS key for auto-unseal)
module "wi_openbao" {
  source              = "./workload_identity"
  service_account_id  = "${trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 12)), "-")}-${local.wi_env_slug}-openbao-wi"
  project_id          = var.project_id
  namespace           = "openbao"
  k8s_service_account = "openbao"
  depends_on          = [google_container_cluster.autopilot_cluster]
}

resource "google_kms_crypto_key_iam_member" "openbao" {
  count         = local.create_kms ? 1 : 0
  crypto_key_id = google_kms_crypto_key.openbao[0].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${module.wi_openbao.email}"
}

# 2. External Secrets Operator
module "wi_external_secrets" {
  source              = "./workload_identity"
  service_account_id  = "${trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 16)), "-")}-${local.wi_env_slug}-eso-wi"
  project_id          = var.project_id
  namespace           = "external-secrets"
  k8s_service_account = "external-secrets"
  depends_on          = [google_container_cluster.autopilot_cluster]
}

resource "google_project_iam_member" "external_secrets" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${module.wi_external_secrets.email}"

  condition {
    title       = "scope-secrets-to-project-env-prefix"
    description = "Restrict External Secrets Operator access to secrets prefixed for this project and environment"
    # Secret Manager puts the project number in resource.name, so only the part after it can be compared
    expression = "resource.name.extract('/secrets/{name}/versions/').startsWith('${var.project_name}-${var.environment}-')"
  }
}

# 3. Trivy Operator (Workload Identity GAR reader; zero paid Artifact Analysis)
module "wi_trivy_operator" {
  source              = "./workload_identity"
  service_account_id  = "${trimsuffix(substr(var.project_name, 0, min(length(var.project_name), 14)), "-")}-${local.wi_env_slug}-trivy-wi"
  project_id          = var.project_id
  namespace           = "trivy-system"
  k8s_service_account = "trivy-operator"
  depends_on          = [google_container_cluster.autopilot_cluster]
}

resource "google_artifact_registry_repository_iam_member" "trivy_operator_ar_reader" {
  project    = var.project_id
  location   = google_artifact_registry_repository.apps.location
  repository = google_artifact_registry_repository.apps.repository_id
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${module.wi_trivy_operator.email}"
}

output "openbao_wi_email" {
  value = module.wi_openbao.email
}

output "external_secrets_wi_email" {
  value = module.wi_external_secrets.email
}

output "trivy_operator_wi_email" {
  value = module.wi_trivy_operator.email
}
