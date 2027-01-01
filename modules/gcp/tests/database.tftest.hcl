# Offline contract for the cloud-boot-app database. No GCP project is contacted.

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
  project_name = "acme"
  environment  = "dev"
  project_id   = "example-project"
  region       = "us-central1"
  database = {
    instance_type       = "db-f1-micro"
    high_availability   = false
    backup_days         = 1
    deletion_protection = false
  }
}

run "always_private_encrypted_and_backed_up" {
  command = plan

  assert {
    condition     = google_sql_database_instance.app.database_version == "POSTGRES_17" && google_sql_database_instance.app.settings[0].edition == "ENTERPRISE"
    error_message = "Enterprise Plus, the default from version 16, refuses these machine types."
  }
  assert {
    condition     = !google_sql_database_instance.app.settings[0].ip_configuration[0].ipv4_enabled && google_sql_database_instance.app.settings[0].ip_configuration[0].ssl_mode == "ENCRYPTED_ONLY"
    error_message = "The database must have no public address and refuse connections without TLS."
  }
  assert {
    condition     = google_sql_database_instance.app.settings[0].backup_configuration[0].enabled
    error_message = "Backups must be on."
  }
}

run "temporal_shares_the_private_connection" {
  command = plan
  variables {
    enable_temporal_cloudsql = true
  }

  assert {
    condition     = length(google_sql_database_instance.temporal) == 1 && google_service_networking_connection.managed_services.service == "servicenetworking.googleapis.com"
    error_message = "A network can hold only one connection, so both databases must use the same one."
  }
}

run "backups_cannot_be_switched_off" {
  command = plan
  variables {
    database = {
      instance_type       = "db-f1-micro"
      high_availability   = false
      backup_days         = 0
      deletion_protection = false
    }
  }

  expect_failures = [var.database]
}
