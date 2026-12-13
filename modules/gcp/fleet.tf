# GKE Fleet Membership (ArgoCD owns GitOps sync; ConfigManagement omitted to avoid dual-GitOps conflict)
resource "google_gke_hub_membership" "membership" {
  membership_id = "${var.project_name}-${var.environment}-membership"
  project       = var.project_id

  endpoint {
    gke_cluster {
      resource_link = "//container.googleapis.com/${google_container_cluster.autopilot_cluster.id}"
    }
  }
}

# Google-managed Cloud Service Mesh (replaces self-hosted istio-base/istio-cni/istiod on GKE Autopilot)
resource "google_gke_hub_feature" "mesh" {
  name       = "servicemesh"
  location   = "global"
  project    = var.project_id
  depends_on = [google_project_service.required]
}

resource "google_gke_hub_feature_membership" "mesh" {
  location   = "global"
  feature    = google_gke_hub_feature.mesh.name
  membership = google_gke_hub_membership.membership.membership_id
  project    = var.project_id

  mesh {
    management = "MANAGEMENT_AUTOMATIC"
  }
}
