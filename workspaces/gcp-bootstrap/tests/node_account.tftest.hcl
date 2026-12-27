# Offline contract for the account GKE nodes run as. No GCP project is contacted.

mock_provider "google" {}
mock_provider "random" {}

variables {
  billing_account_id   = "000000-000000-000000"
  developer_user_email = "dev@example.com"
}

run "nodes_get_narrow_roles_and_lose_editor" {
  command = plan

  assert {
    condition     = toset(keys(google_project_iam_member.node_roles)) == toset(["roles/artifactregistry.reader", "roles/container.defaultNodeServiceAccount"])
    error_message = "Nodes need image pulls, logs and metrics, and nothing else."
  }
  assert {
    condition     = google_project_default_service_accounts.no_editor[0].action == "DEPRIVILEGE"
    error_message = "The default account must not keep Editor."
  }
}

run "can_be_switched_off" {
  command = plan

  variables {
    restrict_default_node_account = false
  }

  assert {
    condition     = length(google_project_default_service_accounts.no_editor) + length(google_project_iam_member.node_roles) == 0
    error_message = "Off must leave the project as it was."
  }
}
