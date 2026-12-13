aws_region   = "us-east-2"
environment  = "dev"
project_name = "three-service-mesh"
vpc_cidr     = "10.10.0.0/16"
cluster_size = "small"

single_nat_gateway         = true
enable_ssm_bastion         = false
eks_endpoint_public_access = true
# eks_endpoint_public_cidrs is passed on the command line (your workstation /32)
log_retention_days = 7
