# These moved to workspaces/aws-bootstrap, because an account or region has one of each, however many clusters it
# has. Terraform forgets the old ones instead of deleting them: that would delete findings, stop logging and lift
# the public access block.
removed {
  from = aws_guardduty_detector.eks
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_guardduty_detector_feature.eks_audit_logs
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_guardduty_detector_feature.eks_runtime_monitoring
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_account_public_access_block.baseline
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_cloudtrail.baseline
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket.cloudtrail
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_ownership_controls.cloudtrail
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_public_access_block.cloudtrail
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_versioning.cloudtrail
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_server_side_encryption_configuration.cloudtrail
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_lifecycle_configuration.cloudtrail
  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_s3_bucket_policy.cloudtrail
  lifecycle {
    destroy = false
  }
}
