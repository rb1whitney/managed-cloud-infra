# Runtime threat detection for EKS (GuardDuty EKS Audit Logs + Runtime Monitoring)
# A region holds one detector, and deleting it deletes its findings. Both toggles share this one so that
# switching between them never replaces it.
resource "aws_guardduty_detector" "eks" {
  count  = var.enable_guardduty_eks_runtime || var.enable_account_baseline ? 1 : 0
  enable = true
}

resource "aws_guardduty_detector_feature" "eks_audit_logs" {
  count       = var.enable_guardduty_eks_runtime ? 1 : 0
  detector_id = aws_guardduty_detector.eks[0].id
  name        = "EKS_AUDIT_LOGS"
  status      = "ENABLED"
}

resource "aws_guardduty_detector_feature" "eks_runtime_monitoring" {
  count       = var.enable_guardduty_eks_runtime ? 1 : 0
  detector_id = aws_guardduty_detector.eks[0].id
  name        = "EKS_RUNTIME_MONITORING"
  status      = "ENABLED"

  additional_configuration {
    name   = "EKS_ADDON_MANAGEMENT"
    status = "ENABLED"
  }
}
