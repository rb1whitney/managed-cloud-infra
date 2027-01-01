aws_region   = "us-east-2"
environment  = "prod"
vpc_cidr     = "10.30.0.0/16"
cluster_size = "large"

single_nat_gateway         = false
enable_ssm_bastion         = true
eks_endpoint_public_access = false
log_retention_days         = 90
cluster_log_types          = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
flow_log_traffic_type      = "ALL"

# Applications: read by the scripts and manifests through the deployment output
services              = ["edge-gateway", "cloud-boot-app", "audit-service"]
image_tag             = "v0.1.1"
app_components        = ["sizes/large", "zone-spread"]
platform_values_files = ["values-aws.yaml", "values-aws-staging.yaml"]

# PostgreSQL for cloud-boot-app
database = {
  instance_type       = "db.t4g.medium"
  high_availability   = true
  backup_days         = 30
  deletion_protection = true
}
