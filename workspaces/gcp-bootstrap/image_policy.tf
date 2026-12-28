# Binary Authorization: only listed images may run (enable_binauthz_enforcement). A project has a single
# policy for all its clusters, so it lives here, and the deployer that runs cluster applies cannot change it.

locals {
  # In a pattern, * stops at the next slash and ** does not
  binauthz_images = distinct(concat(
    [
      "gke.gcr.io/**",
      "gcr.io/gke-release/**",
      "us-docker.pkg.dev/gke-release/**",
      "${var.region}-artifactregistry.gcr.io/gke-release/**",
      "${var.region}-docker.pkg.dev/${google_project.dev.project_id}/**",
      "docker.io/aquasec/*",
      "ghcr.io/aquasecurity/*",
      "registry.k8s.io/*",
      # Apps that gitops-platform/values.yaml turns on: ArgoCD, External Secrets, Crossplane, Gatekeeper, OpenBao
      "quay.io/argoproj/argocd:*",
      "ecr-public.aws.com/docker/library/redis:*",
      "ghcr.io/external-secrets/external-secrets:*",
      "xpkg.crossplane.io/crossplane/crossplane:*",
      "docker.io/openpolicyagent/gatekeeper:*",
      "docker.io/openpolicyagent/gatekeeper-crds:*",
      "docker.io/curlimages/curl:*", # Gatekeeper install hook
      "quay.io/openbao/openbao:*",
      "docker.io/hashicorp/vault-k8s:*", # OpenBao injector
    ],
    var.allow_temporal_images ? [
      "docker.io/temporalio/*",
      "docker.io/bitnami/*",
      "docker.io/library/postgres",
      "docker.io/library/postgres:*",
    ] : [],
    # By digest only: bin/xcloud_mtls.py pins both
    var.enable_cross_cloud ? ["docker.io/envoyproxy/envoy@*", "docker.io/library/python@*"] : [],
    var.binauthz_extra_images,
  ))
}

resource "google_project_service" "binauthz" {
  count              = var.enable_binauthz_enforcement ? 1 : 0
  project            = google_project.dev.project_id
  service            = "binaryauthorization.googleapis.com"
  disable_on_destroy = false
}

resource "google_binary_authorization_policy" "image_allowlist" {
  count                         = var.enable_binauthz_enforcement ? 1 : 0
  project                       = google_project.dev.project_id
  description                   = "Only images listed in workspaces/gcp-bootstrap/image_policy.tf may run"
  global_policy_evaluation_mode = "ENABLE"

  dynamic "admission_whitelist_patterns" {
    for_each = local.binauthz_images
    content {
      name_pattern = admission_whitelist_patterns.value
    }
  }

  default_admission_rule {
    evaluation_mode  = "ALWAYS_DENY"
    enforcement_mode = var.binauthz_dry_run ? "DRYRUN_AUDIT_LOG_ONLY" : "ENFORCED_BLOCK_AND_AUDIT_LOG"
  }

  depends_on = [google_project_service.binauthz]
}
