# Offline contract for the account GKE nodes run as. No GCP project is contacted.

mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/example/serviceAccounts/terraform-deployer@example.iam.gserviceaccount.com"
      email = "terraform-deployer@example.iam.gserviceaccount.com"
    }
  }
}
mock_provider "random" {
  mock_resource "random_id" {
    defaults = { hex = "abc123" }
  }
}

variables {
  project_name         = "three-service-mesh"
  billing_account_id   = "000000-000000-000000"
  developer_user_email = "dev@example.com"
}

run "default_changes_nothing_about_existing_roles" {
  command = plan

  assert {
    condition     = length(google_project_default_service_accounts.no_editor) == 0
    error_message = "Stripping roles can break other workloads, so it must be asked for."
  }
  assert {
    condition     = !contains(keys(google_project_iam_member.deployer_roles), "roles/iam.workloadIdentityPoolAdmin")
    error_message = "Only a project that links to another cloud needs to manage identity pools."
  }
}

run "nodes_lose_editor_when_asked" {
  variables {
    restrict_default_node_account = true
    enable_cross_cloud            = true
  }

  assert {
    condition     = google_project_default_service_accounts.no_editor[0].action == "DEPRIVILEGE"
    error_message = "The default account must not keep Editor."
  }
  assert {
    condition     = toset(keys(google_project_iam_member.node_roles)) == toset(["roles/artifactregistry.reader", "roles/container.defaultNodeServiceAccount"])
    error_message = "Nodes need image pulls, logs and metrics, and nothing else."
  }
  assert {
    condition     = contains(keys(google_project_iam_member.deployer_roles), "roles/iam.workloadIdentityPoolAdmin")
    error_message = "enable_cross_cloud creates an identity pool."
  }
}

run "switching_it_off_leaves_nodes_working" {
  assert {
    condition     = length(google_project_default_service_accounts.no_editor) == 0 && length(google_project_iam_member.node_roles) == 2
    error_message = "Without these roles nodes cannot pull images."
  }
}
