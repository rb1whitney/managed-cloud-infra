# Offline contract for the cross-cloud toggle. No AWS account is contacted.

mock_provider "aws" {
  mock_data "aws_iam_session_context" {
    defaults = { issuer_arn = "arn:aws:iam::111122223333:role/terraform-deployer" }
  }
  mock_data "aws_caller_identity" {
    defaults = { arn = "arn:aws:sts::111122223333:assumed-role/terraform-deployer/session" }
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
  database = {
    instance_type       = "db.t4g.micro"
    high_availability   = false
    backup_days         = 1
    deletion_protection = false
  }
  services                  = ["edge-gateway", "cloud-boot-app", "audit-service"]
  project_name              = "three-service-mesh"
  environment               = "dev"
  single_nat_gateway        = true
  eks_endpoint_public_cidrs = ["203.0.113.10/32"]
  cluster_size              = "small"
}

run "off_by_default" {
  command = plan

  assert {
    condition     = length(aws_iam_openid_connect_provider.gke) + length(module.irsa_cross_cloud) + length(aws_secretsmanager_secret.cross_cloud) == 0
    error_message = "No other cloud may be trusted unless the toggle is on."
  }
}

run "on_trusts_one_gke_cluster" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_gke_issuer = "https://container.googleapis.com/v1/projects/p/locations/us-central1/clusters/c"
  }

  assert {
    condition     = aws_iam_openid_connect_provider.gke[0].url == var.cross_cloud_gke_issuer
    error_message = "Trust must name the exact GKE cluster."
  }
  assert {
    condition     = tolist(aws_iam_openid_connect_provider.gke[0].client_id_list) == tolist(["sts.amazonaws.com"])
    error_message = "Only tokens minted for AWS STS may be accepted."
  }
}

run "on_without_a_cluster_is_refused" {
  command = plan

  variables {
    enable_cross_cloud = true
  }

  expect_failures = [aws_iam_openid_connect_provider.gke]
}

run "issuer_must_be_a_gke_cluster" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_gke_issuer = "https://accounts.google.com"
  }

  expect_failures = [var.cross_cloud_gke_issuer]
}

run "the_key_works_only_through_secrets_manager" {
  command = plan

  variables {
    enable_cross_cloud     = true
    cross_cloud_gke_issuer = "https://container.googleapis.com/v1/projects/p/locations/us-central1/clusters/c"
  }

  override_resource {
    target          = aws_secretsmanager_secret.cross_cloud
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:us-east-2:111122223333:secret:marker" }
  }
  override_resource {
    target          = aws_kms_key.eks
    override_during = plan
    values          = { arn = "arn:aws:kms:us-east-2:111122223333:key/k" }
  }
  override_data {
    target = data.aws_region.cross_cloud
    values = { name = "us-east-2" }
  }

  assert {
    condition     = jsondecode(aws_iam_policy.cross_cloud[0].policy).Statement[1].Condition.StringEquals["kms:ViaService"] == "secretsmanager.us-east-2.amazonaws.com"
    error_message = "The peer must not call the cluster's KMS key directly."
  }
}
