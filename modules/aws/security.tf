# GuardDuty moved to workspaces/aws-bootstrap: a region holds one detector, however many clusters it has.
# Terraform forgets the old one instead of deleting it, because deleting it deletes its findings.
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
