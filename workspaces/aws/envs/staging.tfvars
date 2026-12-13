aws_region   = "us-east-2"
environment  = "staging"
project_name = "three-service-mesh"
vpc_cidr     = "10.20.0.0/16"
cluster_size = "medium"

single_nat_gateway         = false
enable_ssm_bastion         = false
eks_endpoint_public_access = true
# eks_endpoint_public_cidrs is passed on the command line (your workstation /32)
log_retention_days = 14
flow_log_traffic_type        = "ALL"
enable_guardduty_eks_runtime = true
