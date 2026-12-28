# Offline contract for the one-time account bootstrap.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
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

run "guardrails" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.tfstate.versioning_configuration[0].status == "Enabled"
    error_message = "State bucket must be versioned (required for recovery with S3 locking)."
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.tfstate.block_public_policy && aws_s3_bucket_public_access_block.tfstate.restrict_public_buckets
    error_message = "State bucket must block public access."
  }
  assert {
    condition     = aws_budgets_budget.monthly.cost_types[0].include_credit == false
    error_message = "Budget must track gross spend, otherwise credits hide it."
  }
  assert {
    condition = toset([for n in aws_budgets_budget.monthly.notification : "${n.notification_type}-${n.threshold}"]) == toset([
      "ACTUAL-25", "ACTUAL-50", "ACTUAL-100", "FORECASTED-80"
    ])
    error_message = "Expected 25/50/100 actual and 80 forecasted alerts."
  }
}

run "rejects_root_principal" {
  command = plan

  variables {
    developer_principal_arn = "arn:aws:iam::111122223333:root"
  }

  expect_failures = [var.developer_principal_arn]
}
