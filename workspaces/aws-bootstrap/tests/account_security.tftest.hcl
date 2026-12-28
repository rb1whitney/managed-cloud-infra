# Offline contract for the settings an account has only one of. No AWS account is contacted.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  project_name            = "three-service-mesh"
  developer_principal_arn = "arn:aws:iam::111122223333:user/dev"
  notification_email      = "alerts@example.com"
}

run "off_by_default" {
  command = plan

  assert {
    condition = (
      length(aws_s3_account_public_access_block.baseline) +
      length(aws_s3_bucket.cloudtrail) +
      length(aws_cloudtrail.baseline) +
      length(aws_guardduty_detector.main) == 0
    )
    error_message = "Account baseline resources must not be created unless enable_account_baseline is true."
  }
}

run "on_creates_all_baseline_controls" {
  command = plan

  override_resource {
    target          = aws_s3_bucket.cloudtrail
    override_during = plan
    values = {
      arn = "arn:aws:s3:::three-service-mesh-cloudtrail-111122223333"
    }
  }

  variables {
    enable_account_baseline = true
    enable_s3_account_block = true
  }

  assert {
    condition = (
      aws_s3_account_public_access_block.baseline[0].block_public_acls == true &&
      aws_s3_account_public_access_block.baseline[0].block_public_policy == true &&
      aws_s3_account_public_access_block.baseline[0].ignore_public_acls == true &&
      aws_s3_account_public_access_block.baseline[0].restrict_public_buckets == true
    )
    error_message = "Account S3 Block Public Access must enable all four settings."
  }

  assert {
    condition = (
      aws_cloudtrail.baseline[0].is_multi_region_trail == true &&
      aws_cloudtrail.baseline[0].enable_log_file_validation == true &&
      aws_cloudtrail.baseline[0].include_global_service_events == true
    )
    error_message = "CloudTrail must be multi-region with global events and log file validation enabled."
  }

  assert {
    condition = (
      aws_s3_bucket_public_access_block.cloudtrail[0].block_public_acls == true &&
      aws_s3_bucket_public_access_block.cloudtrail[0].block_public_policy == true &&
      aws_s3_bucket_public_access_block.cloudtrail[0].ignore_public_acls == true &&
      aws_s3_bucket_public_access_block.cloudtrail[0].restrict_public_buckets == true
    )
    error_message = "CloudTrail bucket must block all public access."
  }

  assert {
    condition     = aws_s3_bucket_versioning.cloudtrail[0].versioning_configuration[0].status == "Enabled"
    error_message = "CloudTrail bucket must enable versioning."
  }

  assert {
    condition = anytrue([
      for r in aws_s3_bucket_server_side_encryption_configuration.cloudtrail[0].rule :
      r.apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    ])
    error_message = "CloudTrail bucket must enforce server-side encryption."
  }

  assert {
    condition = anytrue([
      for r in aws_s3_bucket_lifecycle_configuration.cloudtrail[0].rule :
      r.status == "Enabled" && r.expiration[0].days == 90
    ])
    error_message = "CloudTrail bucket must expire logs after 90 days."
  }

  assert {
    condition = (
      strcontains(aws_s3_bucket_policy.cloudtrail[0].policy, "aws:SecureTransport") &&
      strcontains(aws_s3_bucket_policy.cloudtrail[0].policy, "aws:SourceArn") &&
      strcontains(aws_s3_bucket_policy.cloudtrail[0].policy, "three-service-mesh-baseline")
    )
    error_message = "CloudTrail bucket policy must enforce TLS-only and restrict writes via aws:SourceArn."
  }

  assert {
    condition     = length(aws_guardduty_detector.main) == 1 && aws_guardduty_detector.main[0].enable == true
    error_message = "GuardDuty detector must be enabled when enable_account_baseline is true."
  }
}

run "guardduty_keeps_its_address_when_eks_runtime_is_added" {
  command = plan

  variables {
    enable_account_baseline      = true
    enable_guardduty_eks_runtime = true
  }

  assert {
    condition     = length(aws_guardduty_detector.main) == 1
    error_message = "Both toggles must share one detector: replacing it deletes its findings."
  }
}

run "audit_logs_survive_unless_deletion_is_allowed" {
  command = plan

  variables {
    enable_account_baseline = true
  }

  assert {
    condition     = aws_s3_bucket.cloudtrail[0].force_destroy == false
    error_message = "Turning the baseline off must not delete the audit logs, in any environment."
  }
}

run "audit_log_deletion_can_be_allowed" {
  command = plan

  variables {
    enable_account_baseline  = true
    allow_audit_log_deletion = true
  }

  assert {
    condition     = aws_s3_bucket.cloudtrail[0].force_destroy == true
    error_message = "A throwaway test account must be able to remove everything."
  }
}

run "s3_account_block_is_its_own_decision" {
  command = plan

  variables {
    enable_account_baseline = true
  }

  assert {
    condition     = length(aws_s3_account_public_access_block.baseline) == 0
    error_message = "It changes every bucket in the account, so logging must not bring it along."
  }
}

run "cluster_deployer_cannot_undo_them" {
  command = plan

  # Action lists may hold wildcards, so they are matched the way IAM matches them
  assert {
    condition = alltrue(flatten([
      for policy in [data.aws_iam_policy_document.scoped_iam, data.aws_iam_policy_document.workload_boundary] : [
        for action in [
          "cloudtrail:StopLogging", "cloudtrail:DeleteTrail", "cloudtrail:PutEventSelectors",
          "guardduty:DeleteDetector", "guardduty:UpdateDetector", "guardduty:CreateFilter", "guardduty:UpdateFilter",
          "guardduty:ArchiveFindings", "guardduty:CreateIPSet", "s3:PutAccountPublicAccessBlock",
          ] : anytrue([
            for s in policy.statement : s.effect == "Deny" && anytrue([
              for pattern in coalesce(s.actions, []) : can(regex("^${replace(pattern, "*", ".*")}$", action))
            ])
        ])
      ]
    ]))
    error_message = "Neither the deployer nor a role it creates may switch off or blind logging, detection or the S3 block."
  }
  assert {
    condition = alltrue([
      for policy in [data.aws_iam_policy_document.scoped_iam, data.aws_iam_policy_document.workload_boundary] : anytrue([
        for s in policy.statement : s.effect == "Deny" && toset(coalesce(s.not_actions, [])) == toset(["s3:Get*", "s3:List*"]) &&
        contains(s.resources, "arn:aws:s3:::three-service-mesh-*cloudtrail-111122223333")
      ])
    ])
    error_message = "They may read the audit logs and nothing else, whatever an earlier version named the bucket."
  }
  assert {
    condition     = !anytrue([for arn in flatten([for s in data.aws_iam_policy_document.scoped_iam.statement : s.resources if s.sid == "ManageEksOidcProviders"]) : strcontains(arn, "container.googleapis.com")])
    error_message = "Trusting GKE must be asked for."
  }
}

run "cross_cloud_lets_the_deployer_trust_gke" {
  command = plan

  variables {
    enable_cross_cloud = true
  }

  assert {
    condition     = anytrue([for arn in flatten([for s in data.aws_iam_policy_document.scoped_iam.statement : s.resources if s.sid == "ManageEksOidcProviders"]) : arn == "arn:aws:iam::111122223333:oidc-provider/container.googleapis.com/*"])
    error_message = "Without this, enable_cross_cloud in workspaces/aws is refused."
  }
}
