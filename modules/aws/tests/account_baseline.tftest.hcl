# Offline contract for the AWS account security baseline toggle. No AWS account is contacted.

mock_provider "aws" {
  mock_data "aws_iam_session_context" {
    defaults = { issuer_arn = "arn:aws:iam::111122223333:role/terraform-deployer" }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
      arn        = "arn:aws:sts::111122223333:assumed-role/terraform-deployer/session"
    }
  }
  mock_data "aws_region" {
    defaults = { name = "us-east-2" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-2a", "us-east-2b", "us-east-2c"] }
  }
}

mock_provider "tls" {
  mock_data "tls_certificate" {
    defaults = { certificates = [{ sha1_fingerprint = "0000000000000000000000000000000000000000" }] }
  }
}

variables {
  project_name              = "three-service-mesh"
  environment               = "dev"
  single_nat_gateway        = true
  eks_endpoint_public_cidrs = ["203.0.113.10/32"]
  cluster_size              = "small"
}

run "off_by_default" {
  command = plan

  assert {
    condition = (
      length(aws_s3_account_public_access_block.baseline) +
      length(aws_s3_bucket.cloudtrail) +
      length(aws_cloudtrail.baseline) +
      length(aws_guardduty_detector.eks) == 0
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
      arn = "arn:aws:s3:::three-service-mesh-dev-cloudtrail-111122223333"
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
      strcontains(aws_s3_bucket_policy.cloudtrail[0].policy, "three-service-mesh-dev-baseline")
    )
    error_message = "CloudTrail bucket policy must enforce TLS-only and restrict writes via aws:SourceArn."
  }

  assert {
    condition     = length(aws_guardduty_detector.eks) == 1 && aws_guardduty_detector.eks[0].enable == true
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
    condition     = length(aws_guardduty_detector.eks) == 1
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
