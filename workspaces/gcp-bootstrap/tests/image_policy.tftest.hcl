# Offline contract for the image allowlist. No GCP project is contacted.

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

run "off_by_default" {
  assert {
    condition     = length(google_binary_authorization_policy.image_allowlist) == 0
    error_message = "The policy is shared by the whole project, so it must be opt-in."
  }
}

run "on_denies_everything_not_listed" {
  variables {
    enable_binauthz_enforcement = true
  }

  assert {
    condition     = google_binary_authorization_policy.image_allowlist[0].default_admission_rule[0].evaluation_mode == "ALWAYS_DENY" && google_binary_authorization_policy.image_allowlist[0].default_admission_rule[0].enforcement_mode == "ENFORCED_BLOCK_AND_AUDIT_LOG"
    error_message = "Unlisted images must be blocked, not just logged."
  }
  assert {
    condition     = google_binary_authorization_policy.image_allowlist[0].global_policy_evaluation_mode == "ENABLE"
    error_message = "GKE's own system images must keep working."
  }
  assert {
    condition = length(setsubtract(
      [
        "quay.io/argoproj/argocd:*", "xpkg.crossplane.io/crossplane/crossplane:*", "docker.io/openpolicyagent/gatekeeper:*",
        "docker.io/openpolicyagent/gatekeeper-crds:*", "docker.io/curlimages/curl:*", "quay.io/openbao/openbao:*",
        "docker.io/hashicorp/vault-k8s:*",
      ],
      google_binary_authorization_policy.image_allowlist[0].admission_whitelist_patterns[*].name_pattern,
    )) == 0
    error_message = "Every platform app that gitops-platform/values.yaml turns on must be allowed."
  }
  assert {
    condition     = !anytrue([for p in google_binary_authorization_policy.image_allowlist[0].admission_whitelist_patterns[*].name_pattern : can(regex("temporalio|envoyproxy", p))])
    error_message = "Images of switched-off features must stay blocked."
  }
}

run "dry_run_only_logs" {
  variables {
    enable_binauthz_enforcement = true
    binauthz_dry_run            = true
  }

  assert {
    condition     = google_binary_authorization_policy.image_allowlist[0].default_admission_rule[0].enforcement_mode == "DRYRUN_AUDIT_LOG_ONLY"
    error_message = "A dry run must not block anything."
  }
}

run "features_bring_their_own_images" {
  variables {
    enable_binauthz_enforcement = true
    allow_temporal_images       = true
    enable_cross_cloud          = true
    binauthz_extra_images       = ["ghcr.io/example/tool:*"]
  }

  assert {
    condition = length(setsubtract(
      ["docker.io/temporalio/*", "docker.io/envoyproxy/envoy@*", "ghcr.io/example/tool:*"],
      google_binary_authorization_policy.image_allowlist[0].admission_whitelist_patterns[*].name_pattern,
    )) == 0
    error_message = "Every enabled feature needs its images."
  }
}

run "whole_registries_cannot_be_allowed" {
  command = plan

  variables {
    enable_binauthz_enforcement = true
    binauthz_extra_images       = ["docker.io/*"]
  }

  expect_failures = [var.binauthz_extra_images]
}

run "part_of_a_name_cannot_be_a_wildcard" {
  command = plan

  variables {
    enable_binauthz_enforcement = true
    binauthz_extra_images       = ["docker.io/l**"]
  }

  expect_failures = [var.binauthz_extra_images]
}

run "images_of_every_environment_are_allowed" {
  variables {
    enable_binauthz_enforcement = true
  }

  assert {
    condition     = contains(google_binary_authorization_policy.image_allowlist[0].admission_whitelist_patterns[*].name_pattern, "us-central1-docker.pkg.dev/three-service-mesh-dev-abc123/**")
    error_message = "One policy serves every cluster in the project, so it must cover each environment's registry."
  }
  assert {
    condition     = !contains(keys(google_project_iam_member.deployer_roles), "roles/binaryauthorization.policyEditor")
    error_message = "A cluster apply must not be able to weaken the policy."
  }
}
