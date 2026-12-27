# Offline contract for the cross-cloud toggle. No GCP project is contacted.

mock_provider "google" {}
mock_provider "google-beta" {}

variables {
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
