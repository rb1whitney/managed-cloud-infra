# Offline contract for the cloud-boot-app database. No AWS account is contacted.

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
  services           = ["edge-gateway", "cloud-boot-app", "audit-service"]
  project_name       = "acme"
  environment        = "dev"
  enable_ssm_bastion = false
  database = {
    instance_type       = "db.t4g.micro"
    high_availability   = false
    backup_days         = 1
    deletion_protection = false
  }
}

run "always_private_encrypted_and_backed_up" {
  command = plan

  assert {
    condition     = aws_db_instance.app.engine == "postgres" && !aws_db_instance.app.publicly_accessible && aws_db_instance.app.storage_encrypted
    error_message = "The database must be private, encrypted PostgreSQL."
  }
  assert {
    condition     = aws_db_instance.app.backup_retention_period == 1
    error_message = "Dev keeps one day of backups."
  }
  assert {
    condition     = one(aws_db_parameter_group.app.parameter).name == "rds.force_ssl" && one(aws_db_parameter_group.app.parameter).value == "1"
    error_message = "Connections without TLS must be refused."
  }
  assert {
    condition     = aws_security_group_rule.database_from_nodes.from_port == 5432 && aws_security_group_rule.database_from_nodes.cidr_blocks == null
    error_message = "Only the node security group may connect, never an address range."
  }
  assert {
    condition     = aws_db_instance.app.password == null
    error_message = "No password may reach the Terraform state."
  }
  assert {
    condition     = output.deployment.database_instance == "acme-dev-cloud-boot-app" && output.deployment.database_cidr == "10.0.0.0/16"
    error_message = "Scripts and manifests use these names."
  }
}

run "prod_keeps_a_final_snapshot" {
  command = plan
  variables {
    environment = "prod"
    database = {
      instance_type       = "db.t4g.medium"
      high_availability   = true
      backup_days         = 30
      deletion_protection = true
    }
  }

  assert {
    condition     = aws_db_instance.app.multi_az && aws_db_instance.app.deletion_protection && !aws_db_instance.app.skip_final_snapshot
    error_message = "Prod must survive a zone failure and a mistaken destroy."
  }
}

run "backups_cannot_be_switched_off" {
  command = plan
  variables {
    database = {
      instance_type       = "db.t4g.micro"
      high_availability   = false
      backup_days         = 0
      deletion_protection = false
    }
  }

  expect_failures = [var.database]
}
