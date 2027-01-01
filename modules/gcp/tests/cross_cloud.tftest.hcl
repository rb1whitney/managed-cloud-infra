# Offline contract for the cross-cloud toggle. No GCP project is contacted.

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

run "off_by_default" {
  command = plan

  assert {
    condition     = length(google_iam_workload_identity_pool.cross_cloud) + length(google_storage_bucket.cross_cloud) == 0
    error_message = "No other cloud may be trusted unless the toggle is on."
  }
  assert {
    condition     = google_compute_router_nat.main[0].nat_ip_allocate_option == "AUTO_ONLY" && length(google_compute_firewall.allow_https_egress) == 0
    error_message = "The network must stay as it was."
  }
}

run "on_trusts_one_eks_service_account" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_eks_issuer = "https://oidc.eks.us-east-2.amazonaws.com/id/0123456789ABCDEF0123456789ABCDEF"
  }

  assert {
    condition     = google_iam_workload_identity_pool_provider.cross_cloud[0].oidc[0].issuer_uri == var.cross_cloud_eks_issuer
    error_message = "Trust must name the exact EKS cluster."
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.cross_cloud[0].attribute_condition == "assertion.sub == 'system:serviceaccount:xcloud-mtls:xcloud-mtls'"
    error_message = "Only the cross-cloud workload may federate."
  }
  assert {
    condition     = google_storage_bucket_iam_member.cross_cloud[0].role == "roles/storage.objectViewer" && google_storage_bucket.cross_cloud[0].public_access_prevention == "enforced"
    error_message = "The peer gets read access to one private bucket."
  }
  assert {
    condition     = google_compute_router_nat.main[0].nat_ip_allocate_option == "MANUAL_ONLY" && length(google_compute_address.cross_cloud_nat) == 1
    error_message = "The peer allows one address, so it must not change."
  }
  assert {
    condition     = length(google_compute_firewall.allow_https_egress) == 1
    error_message = "The peer is reached on 443, which deny_all_egress would block."
  }
}

run "grants_one_object_and_never_deletes_foreign_data" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_eks_issuer = "https://oidc.eks.us-east-2.amazonaws.com/id/0123456789ABCDEF0123456789ABCDEF"
  }

  assert {
    condition     = google_storage_bucket_iam_member.cross_cloud[0].condition[0].expression == "resource.name == 'projects/_/buckets/example-project-cross-cloud/objects/marker'"
    error_message = "The peer may read the marker, not whatever else lands in the bucket."
  }
  assert {
    condition     = google_storage_bucket.cross_cloud[0].force_destroy == false
    error_message = "Turning the link off must not delete objects somebody else put there."
  }
  assert {
    condition     = length(google_compute_firewall.allow_https_egress[0].log_config) == 1
    error_message = "Traffic to the internet must be logged."
  }
}

run "the_fixed_address_can_come_first_and_stay" {
  command = plan

  variables {
    reserve_nat_ip = true
  }

  assert {
    condition     = length(google_compute_address.cross_cloud_nat) == 1 && google_compute_router_nat.main[0].nat_ip_allocate_option == "MANUAL_ONLY"
    error_message = "Switching addresses drops connections, so it must be possible to do it separately."
  }
  assert {
    condition     = length(google_iam_workload_identity_pool.cross_cloud) == 0
    error_message = "A fixed address must not bring trust along."
  }
}

run "an_existing_network_must_name_its_addresses" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_eks_issuer = "https://oidc.eks.us-east-2.amazonaws.com/id/0123456789ABCDEF0123456789ABCDEF"
    network_id             = "projects/example-project/global/networks/shared"
    subnetwork_id          = "projects/example-project/regions/us-central1/subnetworks/shared"
  }

  expect_failures = [google_iam_workload_identity_pool.cross_cloud]
}

run "on_without_a_cluster_is_refused" {
  command = plan

  variables {
    enable_cross_cloud = true
  }

  expect_failures = [google_iam_workload_identity_pool_provider.cross_cloud]
}

run "issuer_must_be_an_eks_cluster" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_eks_issuer = "https://token.actions.githubusercontent.com"
  }

  expect_failures = [var.cross_cloud_eks_issuer]
}
