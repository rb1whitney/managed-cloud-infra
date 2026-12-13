resource "google_artifact_registry_repository" "apps" {
  location      = var.region
  repository_id = "${var.project_name}-${var.environment}-apps"
  description   = "Container images for edge-gateway, cloud-boot-app, and audit-service"
  format        = "DOCKER"
  project       = var.project_id

  depends_on = [google_project_service.required]

  docker_config {
    immutable_tags = true
  }

  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 10
    }
  }

  cleanup_policies {
    id     = "delete-untagged"
    action = "DELETE"
    condition {
      tag_state  = "UNTAGGED"
      older_than = "86400s"
    }
  }
}

output "artifact_registry_url" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}"
}
