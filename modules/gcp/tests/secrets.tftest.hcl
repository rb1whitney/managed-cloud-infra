# Offline contract for what External Secrets may read. No GCP project is contacted.

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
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
