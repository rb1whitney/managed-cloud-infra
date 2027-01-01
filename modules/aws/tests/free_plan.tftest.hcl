# Offline contract for the Free-plan dev and staging profiles. No AWS account is contacted.

mock_provider "aws" {
  mock_data "aws_iam_session_context" {
    defaults = {
      issuer_arn = "arn:aws:iam::111122223333:role/terraform-deployer"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      arn = "arn:aws:sts::111122223333:assumed-role/terraform-deployer/session"
    }
  }
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-2a", "us-east-2b", "us-east-2c"]
    }
  }
}

mock_provider "tls" {
  mock_data "tls_certificate" {
    defaults = {
      certificates = [{ sha1_fingerprint = "0000000000000000000000000000000000000000" }]
    }
  }
}

variables {
  database = {
    instance_type       = "db.t4g.micro"
    high_availability   = false
    backup_days         = 1
    deletion_protection = false
  }
  services                   = ["edge-gateway", "cloud-boot-app", "audit-service"]
  project_name               = "three-service-mesh"
  environment                = "dev"
  enable_ssm_bastion         = false
  single_nat_gateway         = true
  eks_endpoint_public_access = true
  eks_endpoint_public_cidrs  = ["203.0.113.10/32"]
  cluster_size               = "small"
}

run "dev_profile_fits_free_plan" {
  command = plan

  assert {
    condition     = aws_eks_cluster.main.version == "1.36"
    error_message = "EKS version must be in standard support."
  }
  assert {
    condition     = length(setsubtract(aws_eks_node_group.nodes.instance_types, ["m7i-flex.large", "c7i-flex.large"])) == 0
    error_message = "Node types must be Free-plan eligible."
  }
  assert {
    condition     = aws_eks_node_group.nodes.capacity_type == "ON_DEMAND"
    error_message = "Spot must be opt-in."
  }
  assert {
    condition     = aws_eks_node_group.nodes.scaling_config[0].desired_size == 2
    error_message = "Dev runs two nodes."
  }
  assert {
    condition     = aws_kms_key.openbao.enable_key_rotation
    error_message = "OpenBao unseals with its own rotating key."
  }
  assert {
    condition     = aws_secretsmanager_secret.openbao_init.name == "three-service-mesh-ops/dev/openbao-init"
    error_message = "OpenBao recovery material must sit outside the path External Secrets can read."
  }
  assert {
    condition     = contains(keys(aws_secretsmanager_secret.services), "gateway-tls")
    error_message = "The gateway certificate needs a Secrets Manager entry."
  }
  assert {
    condition     = aws_eks_addon.metrics_server.addon_name == "metrics-server"
    error_message = "Autoscalers in the mesh need a metrics server."
  }
  assert {
    condition     = aws_eks_access_entry.admin.principal_arn == "arn:aws:iam::111122223333:role/terraform-deployer"
    error_message = "The applying role must be able to administer the cluster."
  }
  assert {
    condition     = endswith(aws_eks_access_policy_association.admin.policy_arn, "AmazonEKSClusterAdminPolicy")
    error_message = "The applying role needs cluster admin."
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 1 && length(aws_route_table.private) == 2
    error_message = "Dev uses one NAT gateway shared by both private route tables."
  }
  assert {
    condition     = aws_cloudwatch_log_group.eks.retention_in_days == 7
    error_message = "Control plane logs must expire."
  }
  assert {
    condition     = alltrue([for r in aws_ecr_repository.services : r.force_delete])
    error_message = "Non-prod ECR must not block destroy."
  }
}

run "staging_profile_is_zone_redundant" {
  command = plan

  variables {
    environment        = "staging"
    cluster_size       = "medium"
    single_nat_gateway = false
  }

  assert {
    condition     = length(aws_nat_gateway.main) == 2
    error_message = "Staging needs one NAT gateway per AZ."
  }
  assert {
    condition     = aws_eks_node_group.nodes.scaling_config[0].desired_size == 3
    error_message = "Staging runs three nodes."
  }
  assert {
    condition     = length(setsubtract(aws_eks_node_group.nodes.instance_types, ["m7i-flex.large", "c7i-flex.large"])) == 0
    error_message = "Staging node types must be Free-plan eligible."
  }
}

run "bastion_is_free_plan_eligible" {
  command = plan

  variables {
    enable_ssm_bastion = true
  }

  override_data {
    target = data.aws_subnet.bastion_target
    values = { vpc_id = "vpc-0123456789abcdef0" }
  }

  assert {
    condition     = aws_instance.ssm_bastion[0].instance_type == "t4g.micro"
    error_message = "Bastion type must be Free-plan eligible."
  }
}

run "public_endpoint_rejects_open_cidr" {
  command = plan

  variables {
    eks_endpoint_public_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.eks_endpoint_public_cidrs]
}

run "public_endpoint_requires_a_cidr" {
  command = plan

  variables {
    eks_endpoint_public_cidrs = []
  }

  expect_failures = [aws_eks_cluster.main]
}

run "telemetry_matches_gcp" {
  command = plan

  assert {
    condition     = aws_cloudwatch_log_group.application.name == "/aws/eks/three-service-mesh-dev/application" && aws_cloudwatch_log_group.application.retention_in_days == 7
    error_message = "Application logs need their own expiring log group."
  }
  assert {
    condition     = toset(keys(aws_cloudwatch_log_metric_filter.signals)) == toset(["istio_5xx_errors", "eso_sync_failures", "k8s_oom_events"])
    error_message = "Expected the three log metrics GCP has."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.signals["istio_5xx_errors"].threshold == 5 && aws_cloudwatch_metric_alarm.signals["istio_5xx_errors"].period == 60
    error_message = "5xx alarm: more than 5 per minute."
  }
  assert {
    condition = length([
      for s in jsondecode(aws_kms_key.alerts.policy).Statement : s
      if try(s.Principal.Service, "") == "cloudwatch.amazonaws.com" && contains(s.Action, "kms:GenerateDataKey*")
    ]) == 1
    error_message = "CloudWatch must be able to use the key, or no alarm is ever delivered."
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 0
    error_message = "No address may be subscribed unless one is passed in."
  }
  assert {
    condition     = aws_flow_log.vpc[0].traffic_type == "REJECT"
    error_message = "Dev records rejected flows only, to control log cost."
  }
}

run "alerts_email_when_given" {
  command = plan

  variables {
    notification_email = "alerts@example.com"
  }

  assert {
    condition     = aws_sns_topic_subscription.email[0].endpoint == "alerts@example.com"
    error_message = "The given address must receive alarms."
  }
}


run "names_follow_the_project_name" {
  command = plan
  variables {
    project_name = "acme"
    environment  = "qa"
  }

  assert {
    condition = (
      output.deployment.cluster_name == "acme-qa" &&
      output.deployment.store_prefix == "acme/qa" &&
      output.deployment.openbao_init_secret == "acme-ops/qa/openbao-init" &&
      output.deployment.log_group == "/aws/eks/acme-qa/application" &&
      endswith(output.deployment.registry, "/acme-qa")
    )
    error_message = "Scripts and manifests use these names, so they must match the resources."
  }

  assert {
    condition     = toset(keys(aws_ecr_repository.services)) == toset(var.services)
    error_message = "Every service in tfvars needs an image repository."
  }
}
