# Account-level AWS security baseline (enable_account_baseline):
# - S3 Block Public Access for the whole account (all 4 settings)
# - Multi-region CloudTrail with log file validation and private, encrypted, versioned S3 bucket
# - Regional GuardDuty detector (deduplicated with enable_guardduty_eks_runtime)

data "aws_caller_identity" "account_baseline" {}
data "aws_region" "account_baseline" {}
data "aws_partition" "account_baseline" {}

locals {
  cloudtrail_name = "${var.project_name}-${var.environment}-baseline"
  cloudtrail_arn  = "arn:${data.aws_partition.account_baseline.partition}:cloudtrail:${data.aws_region.account_baseline.name}:${data.aws_caller_identity.account_baseline.account_id}:trail/${local.cloudtrail_name}"
}

resource "aws_s3_account_public_access_block" "baseline" {
  count = var.enable_account_baseline ? 1 : 0

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket" "cloudtrail" {
  count = var.enable_account_baseline ? 1 : 0

  bucket        = "${var.project_name}-${var.environment}-cloudtrail-${data.aws_caller_identity.account_baseline.account_id}"
  force_destroy = var.environment != "prod"
}

resource "aws_s3_bucket_ownership_controls" "cloudtrail" {
  count  = var.enable_account_baseline ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "cloudtrail" {
  count  = var.enable_account_baseline ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "cloudtrail" {
  count  = var.enable_account_baseline ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "cloudtrail" {
  count  = var.enable_account_baseline ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "cloudtrail" {
  count  = var.enable_account_baseline ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  rule {
    id     = "expire-cloudtrail-logs-90d"
    status = "Enabled"

    filter {}

    expiration {
      days = 90
    }

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

resource "aws_s3_bucket_policy" "cloudtrail" {
  count  = var.enable_account_baseline ? 1 : 0
  bucket = aws_s3_bucket.cloudtrail[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.cloudtrail[0].arn,
          "${aws_s3_bucket.cloudtrail[0].arn}/*",
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
      {
        Sid       = "AWSCloudTrailAclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.cloudtrail[0].arn
        Condition = {
          StringEquals = {
            "aws:SourceArn" = local.cloudtrail_arn
          }
        }
      },
      {
        Sid       = "AWSCloudTrailWrite"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.cloudtrail[0].arn}/AWSLogs/${data.aws_caller_identity.account_baseline.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl"  = "bucket-owner-full-control"
            "aws:SourceArn" = local.cloudtrail_arn
          }
        }
      },
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.cloudtrail]
}

resource "aws_cloudtrail" "baseline" {
  count = var.enable_account_baseline ? 1 : 0

  name                          = local.cloudtrail_name
  s3_bucket_name                = aws_s3_bucket.cloudtrail[0].id
  include_global_service_events = true
  is_multi_region_trail         = true
  enable_log_file_validation    = true

  depends_on = [aws_s3_bucket_policy.cloudtrail]
}

# Only one GuardDuty detector may exist per region; security.tf owns it when enable_guardduty_eks_runtime is true.
resource "aws_guardduty_detector" "baseline" {
  count  = var.enable_account_baseline && !var.enable_guardduty_eks_runtime ? 1 : 0
  enable = true
}
