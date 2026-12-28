data "aws_caller_identity" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  state_bucket = "${var.project_name}-tfstate-${local.account_id}"
  role_arns    = "arn:aws:iam::${local.account_id}:role/${var.project_name}-*"
  policy_arns  = "arn:aws:iam::${local.account_id}:policy/${var.project_name}-*"
  profile_arns = "arn:aws:iam::${local.account_id}:instance-profile/${var.project_name}-*"
  oidc_arns = concat(
    ["arn:aws:iam::${local.account_id}:oidc-provider/oidc.eks.${var.aws_region}.amazonaws.com/*"],
    var.enable_cross_cloud ? ["arn:aws:iam::${local.account_id}:oidc-provider/container.googleapis.com/*"] : [],
  )
  # Denied to the deployer and, through the boundary, to every role it creates. Clusters change nothing in these
  # services, so whole groups of actions are denied: a filter that hides findings is as bad as no detector.
  account_settings_actions = [
    "cloudtrail:Create*", "cloudtrail:Delete*", "cloudtrail:Put*", "cloudtrail:Stop*", "cloudtrail:Update*",
    "guardduty:Archive*", "guardduty:Create*", "guardduty:Delete*", "guardduty:Disassociate*", "guardduty:Stop*",
    "guardduty:Update*",
    "s3:PutAccountPublicAccessBlock",
  ]
  # The wildcard covers log buckets of an earlier version, which had the environment in their name
  audit_log_arns = [
    "arn:aws:s3:::${var.project_name}-*cloudtrail-${local.account_id}",
    "arn:aws:s3:::${var.project_name}-*cloudtrail-${local.account_id}/*",
  ]
  attachable = [
    "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy",
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore",
    "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy",
    local.policy_arns,
  ]
}

# --- Cost guardrails (created first; everything else spends money) ---
resource "aws_budgets_budget" "monthly" {
  name         = "${var.project_name}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_types {
    include_credit = false
    include_refund = false
  }

  dynamic "notification" {
    for_each = [["ACTUAL", 25], ["ACTUAL", 50], ["ACTUAL", 100], ["FORECASTED", 80]]
    content {
      comparison_operator        = "GREATER_THAN"
      notification_type          = notification.value[0]
      threshold                  = notification.value[1]
      threshold_type             = "PERCENTAGE"
      subscriber_email_addresses = [var.notification_email]
    }
  }
}

# --- Remote state ---
resource "aws_s3_bucket" "tfstate" {
  bucket = local.state_bucket
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
    noncurrent_version_expiration {
      noncurrent_days           = 30
      newer_noncurrent_versions = 5
    }
  }
  depends_on = [aws_s3_bucket_versioning.tfstate]
}

data "aws_iam_policy_document" "tls_only" {
  statement {
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.tfstate.arn, "${aws_s3_bucket.tfstate.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "tfstate" {
  bucket     = aws_s3_bucket.tfstate.id
  policy     = data.aws_iam_policy_document.tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.tfstate]
}

# --- Deployer role (assumed with short-lived credentials from `aws login`) ---
data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [var.developer_principal_arn]
    }
    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
  }
}

resource "aws_iam_role" "deployer" {
  name                 = "terraform-deployer"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
}

# Permissions boundary mandatory on every role the deployer creates (prevents IAM/Org escalation)
data "aws_iam_policy_document" "workload_boundary" {
  statement {
    sid         = "AllowWorkloadServicesExceptIamOrgAccount"
    effect      = "Allow"
    not_actions = ["iam:*", "organizations:*", "account:*"]
    resources   = ["*"]
  }
  statement {
    sid       = "AllowLbControllerIamReadAndSlr"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole", "iam:ListServerCertificates", "iam:GetServerCertificate"]
    resources = ["*"]
  }
  statement {
    sid       = "DenyAccountSettings"
    effect    = "Deny"
    actions   = local.account_settings_actions
    resources = ["*"]
  }
  statement {
    sid         = "DenyAuditLogChanges"
    effect      = "Deny"
    not_actions = ["s3:Get*", "s3:List*"]
    resources   = local.audit_log_arns
  }
}

resource "aws_iam_policy" "deployer_boundary" {
  name        = "${var.project_name}-workload-boundary"
  description = "Mandatory permissions boundary for roles created by terraform-deployer"
  policy      = data.aws_iam_policy_document.workload_boundary.json
}

# Everything except IAM/Organizations; IAM is granted below, scoped by name prefix + boundary
resource "aws_iam_role_policy_attachment" "power_user" {
  role       = aws_iam_role.deployer.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "scoped_iam" {
  statement {
    sid       = "ReadIam"
    actions   = ["iam:Get*", "iam:List*"]
    resources = ["*"]
  }
  statement {
    sid = "CreateProjectRolesWithBoundary"
    actions = [
      "iam:CreateRole", "iam:PutRolePolicy", "iam:PutRolePermissionsBoundary",
    ]
    resources = [local.role_arns]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.deployer_boundary.arn]
    }
  }
  statement {
    sid = "ManageProjectRoles"
    actions = [
      "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy",
      "iam:TagRole", "iam:UntagRole", "iam:DeleteRolePolicy",
    ]
    resources = [local.role_arns]
  }
  statement {
    sid       = "PassProjectRolesToWorkloadServices"
    actions   = ["iam:PassRole"]
    resources = [local.role_arns]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["eks.amazonaws.com", "ec2.amazonaws.com", "vpc-flow-logs.amazonaws.com"]
    }
  }
  statement {
    sid       = "AttachKnownPoliciesWithBoundary"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = [local.role_arns]
    condition {
      test     = "ArnLike"
      variable = "iam:PolicyARN"
      values   = local.attachable
    }
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.deployer_boundary.arn]
    }
  }
  statement {
    sid = "ManageProjectPolicies"
    actions = [
      "iam:CreatePolicy", "iam:DeletePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicyVersion",
      "iam:TagPolicy", "iam:UntagPolicy",
    ]
    resources = [local.policy_arns]
  }
  statement {
    sid = "ManageProjectInstanceProfiles"
    actions = [
      "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:TagInstanceProfile",
      "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
    ]
    resources = [local.profile_arns]
  }
  statement {
    sid = "ManageEksOidcProviders"
    actions = [
      "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider",
      "iam:TagOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint",
    ]
    resources = local.oidc_arns
  }
  # The deployer must never be able to widen itself or remove/alter the permissions boundary
  statement {
    sid    = "DenySelfModification"
    effect = "Deny"
    actions = [
      "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:PutRolePolicy",
      "iam:DeleteRolePolicy", "iam:UpdateAssumeRolePolicy",
    ]
    resources = [aws_iam_role.deployer.arn]
  }
  statement {
    sid       = "DenyBoundaryDeletion"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }
  statement {
    sid    = "DenyBoundaryPolicyModification"
    effect = "Deny"
    actions = [
      "iam:DeletePolicy", "iam:CreatePolicyVersion",
      "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion",
    ]
    resources = [aws_iam_policy.deployer_boundary.arn]
  }
  statement {
    sid       = "DenyAccountSettings"
    effect    = "Deny"
    actions   = local.account_settings_actions
    resources = ["*"]
  }
  statement {
    sid         = "DenyAuditLogChanges"
    effect      = "Deny"
    not_actions = ["s3:Get*", "s3:List*"]
    resources   = local.audit_log_arns
  }
}

resource "aws_iam_role_policy" "scoped_iam" {
  name   = "scoped-iam"
  role   = aws_iam_role.deployer.id
  policy = data.aws_iam_policy_document.scoped_iam.json
}
