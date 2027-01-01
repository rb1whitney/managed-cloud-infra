aws_region   = "us-east-2"
environment  = "staging"
vpc_cidr     = "10.20.0.0/16"
cluster_size = "medium"

single_nat_gateway         = false
enable_ssm_bastion         = false
eks_endpoint_public_access = true
# eks_endpoint_public_cidrs is passed on the command line (your workstation /32)
log_retention_days    = 14
flow_log_traffic_type = "ALL"

# Applications: read by the scripts and manifests through the deployment output
services              = ["edge-gateway", "cloud-boot-app", "audit-service"]
image_tag             = "v0.1.1"
app_components        = ["sizes/medium", "zone-spread"]
platform_values_files = ["values-aws.yaml", "values-aws-staging.yaml"]

# PostgreSQL for cloud-boot-app
database = {
  instance_type       = "db.t4g.micro"
  high_availability   = false
  backup_days         = 7
  deletion_protection = true
}
