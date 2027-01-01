# CloudWatch counterpart of modules/gcp/telemetry.tf. Fluent Bit (gitops-platform) ships the logs
# and drops health probes before ingestion.
data "aws_region" "current" {}

locals {
  name             = "${var.project_name}-${var.environment}"
  metric_namespace = "${var.project_name}/${var.environment}"

  # Patterns match the records Fluent Bit writes (container JSON under log_processed, kernel under MESSAGE)
  log_signals = {
    istio_5xx_errors = {
      pattern   = "{ ($.kubernetes.container_name = \"istio-proxy\") && ($.log_processed.response_code >= 500) }"
      threshold = 5
      title     = "Istio 5xx responses"
    }
    eso_sync_failures = {
      pattern   = "{ ($.kubernetes.namespace_name = \"external-secrets\") && ($.log_processed.level = \"error\") }"
      threshold = 0
      title     = "External Secrets sync errors"
    }
    k8s_oom_events = {
      pattern   = "{ $.MESSAGE = \"*oom-kill:*\" }"
      threshold = 0
      title     = "Kernel OOM kills"
    }
  }
}

resource "aws_cloudwatch_log_group" "application" {
  name              = "/aws/eks/${local.name}/application"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_metric_filter" "signals" {
  for_each       = local.log_signals
  name           = "${local.name}-${each.key}"
  log_group_name = aws_cloudwatch_log_group.application.name
  pattern        = each.value.pattern

  metric_transformation {
    name          = each.key
    namespace     = local.metric_namespace
    value         = "1"
    default_value = "0"
  }
}

# CloudWatch may not use the key AWS manages for SNS, so the topic needs its own
resource "aws_kms_key" "alerts" {
  description             = "CloudWatch alarm messages for ${local.name}"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountAdministers"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "AlarmsPublish"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource  = "*"
        Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } }
      }
    ]
  })
}

resource "aws_sns_topic" "alerts" {
  name              = "${local.name}-alerts"
  kms_master_key_id = aws_kms_key.alerts.arn
}

# AWS sends a confirmation message; nothing is delivered until it is accepted
resource "aws_sns_topic_subscription" "email" {
  count     = var.notification_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.notification_email
}

resource "aws_cloudwatch_metric_alarm" "signals" {
  for_each            = local.log_signals
  alarm_name          = "${local.name}-${each.key}"
  alarm_description   = "${each.value.title}: more than ${each.value.threshold} per minute"
  namespace           = local.metric_namespace
  metric_name         = each.key
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_dashboard" "mesh" {
  dashboard_name = "${local.name}-mesh-overview"
  dashboard_body = jsonencode({
    widgets = concat(
      [for index, key in sort(keys(local.log_signals)) : {
        type = "metric", x = index * 8, y = 0, width = 8, height = 6
        properties = {
          title   = local.log_signals[key].title
          region  = data.aws_region.current.name
          stat    = "Sum"
          period  = 60
          metrics = [[local.metric_namespace, key]]
        }
      }],
      [
        {
          type = "metric", x = 0, y = 6, width = 12, height = 6
          properties = {
            title  = "Node CPU"
            region = data.aws_region.current.name
            stat   = "Average"
            period = 300
            metrics = [[
              "AWS/EC2", "CPUUtilization", "AutoScalingGroupName",
              aws_eks_node_group.nodes.resources[0].autoscaling_groups[0].name
            ]]
          }
        },
        {
          type = "log", x = 12, y = 6, width = 12, height = 6
          properties = {
            title  = "Recent 5xx requests"
            region = data.aws_region.current.name
            query  = "SOURCE '${aws_cloudwatch_log_group.application.name}' | filter log_processed.response_code >= 500 | fields @timestamp, kubernetes.pod_name, log_processed.path, log_processed.response_code | sort @timestamp desc | limit 20"
          }
        }
      ]
    )
  })
}

# --- Log shipper identity ---
resource "aws_iam_policy" "fluent_bit" {
  name        = "${local.name}-fluent-bit"
  description = "Write application logs to this cluster's log group only"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
      Resource = [aws_cloudwatch_log_group.application.arn, "${aws_cloudwatch_log_group.application.arn}:*"]
    }]
  })
}

module "irsa_fluent_bit" {
  source            = "./irsa"
  role_name         = "${local.name}-fluent-bit-irsa"
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = aws_iam_openid_connect_provider.eks.url
  namespace         = "amazon-cloudwatch"
  service_account   = "fluent-bit"
  policy_arns       = [aws_iam_policy.fluent_bit.arn]
}

# --- VPC flow logs ---
resource "aws_cloudwatch_log_group" "flow" {
  count             = local.create_vpc ? 1 : 0
  name              = "/aws/vpc/${local.name}/flow"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role" "flow" {
  count = local.create_vpc ? 1 : 0
  name  = "${local.name}-vpc-flow-logs"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = data.aws_caller_identity.current.account_id
        }
        ArnLike = {
          "aws:SourceArn" = "arn:aws:ec2:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "flow" {
  count = local.create_vpc ? 1 : 0
  name  = "write-flow-logs"
  role  = aws_iam_role.flow[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams", "logs:DescribeLogGroups"]
      Resource = [aws_cloudwatch_log_group.flow[0].arn, "${aws_cloudwatch_log_group.flow[0].arn}:*"]
    }]
  })
}

resource "aws_flow_log" "vpc" {
  count                    = local.create_vpc ? 1 : 0
  vpc_id                   = aws_vpc.main[0].id
  traffic_type             = var.flow_log_traffic_type
  log_destination          = aws_cloudwatch_log_group.flow[0].arn
  iam_role_arn             = aws_iam_role.flow[0].arn
  max_aggregation_interval = 600
}
