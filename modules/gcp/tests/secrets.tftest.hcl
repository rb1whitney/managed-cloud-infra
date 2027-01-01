# Offline contract for what External Secrets may read. No GCP project is contacted.

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
  database = {
    instance_type       = "db-f1-micro"
    high_availability   = false
    backup_days         = 1
    deletion_protection = false
  }
  project_name = "three-service-mesh"
  environment  = "dev"
  project_id   = "example-project"
  region       = "us-central1"
}

run "only_this_environment_and_without_the_project_id" {
  command = plan

  # Secret Manager reports the project number here, so a comparison with the project ID never matches
  assert {
    condition     = google_project_iam_member.external_secrets.condition[0].expression == "resource.name.extract('/secrets/{name}/versions/').startsWith('three-service-mesh-dev-')"
    error_message = "External Secrets must be able to read this environment's secrets and no others."
  }
}

run "names_follow_the_project_name" {
  command = plan
  variables {
    project_name = "acme"
    environment  = "qa"
  }

  assert {
    condition = (
      output.deployment.cluster_name == "acme-qa-gke" &&
      output.deployment.network_name == "acme-qa-vpc" &&
      output.deployment.store_prefix == "acme-qa" &&
      output.deployment.registry == "us-central1-docker.pkg.dev/example-project/acme-qa-apps" &&
      output.deployment.trust_domain == "example-project.svc.id.goog"
    )
    error_message = "Scripts and manifests use these names, so they must match the resources."
  }
}
