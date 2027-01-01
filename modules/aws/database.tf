# PostgreSQL for cloud-boot-app. Every environment has one, so there is no switch to turn it off.

# Only used when this configuration is given an existing VPC
data "aws_vpc" "existing" {
  count = local.create_vpc ? 0 : 1
  id    = aws_eks_cluster.main.vpc_config[0].vpc_id
}

locals {
  database_name = "${var.project_name}-${var.environment}-cloud-boot-app"
  database_cidr = local.create_vpc ? var.vpc_cidr : data.aws_vpc.existing[0].cidr_block
}

resource "aws_db_subnet_group" "app" {
  name        = local.database_name
  description = "Private subnets for ${local.database_name}"
  subnet_ids  = local.private_subnet_ids
}

resource "aws_security_group" "database" {
  name        = "${local.database_name}-db"
  description = "PostgreSQL from the EKS nodes only"
  vpc_id      = aws_eks_cluster.main.vpc_config[0].vpc_id
}

resource "aws_security_group_rule" "database_from_nodes" {
  type                     = "ingress"
  description              = "PostgreSQL from the EKS nodes"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = aws_security_group.database.id
  source_security_group_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}

resource "aws_db_parameter_group" "app" {
  name        = local.database_name
  family      = "postgres17"
  description = "Refuse connections without TLS"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}

# RDS needs a password at creation. This one is never stored: bin/set_database_password.py replaces it.
ephemeral "random_password" "database_initial" {
  length  = 32
  special = false
}

resource "aws_db_instance" "app" {
  identifier     = local.database_name
  engine         = "postgres"
  engine_version = "17"
  instance_class = var.database.instance_type
  db_name        = "cloud_boot_db"

  username            = "app"
  password_wo         = ephemeral.random_password.database_initial.result
  password_wo_version = 1

  storage_type          = "gp3"
  allocated_storage     = 20
  max_allocated_storage = 50
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.app.name
  vpc_security_group_ids = [aws_security_group.database.id]
  parameter_group_name   = aws_db_parameter_group.app.name
  publicly_accessible    = false

  multi_az                  = var.database.high_availability
  backup_retention_period   = var.database.backup_days
  copy_tags_to_snapshot     = true
  deletion_protection       = var.database.deletion_protection
  skip_final_snapshot       = var.environment != "prod"
  final_snapshot_identifier = var.environment == "prod" ? "${local.database_name}-final" : null
}
