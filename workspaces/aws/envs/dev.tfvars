aws_region   = "us-east-2"
environment  = "dev"
vpc_cidr     = "10.10.0.0/16"
cluster_size = "small"

single_nat_gateway         = true
enable_ssm_bastion         = false
eks_endpoint_public_access = true
# eks_endpoint_public_cidrs is passed on the command line (your workstation /32)
log_retention_days = 7

# Applications: read by the scripts and manifests through the deployment output
services              = ["edge-gateway", "cloud-boot-app", "audit-service"]
image_tag             = "v0.1.1"
app_components        = ["sizes/small", "postgres"]
platform_values_files = ["values-aws.yaml"]
