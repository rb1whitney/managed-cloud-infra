aws_region   = "us-east-2"
environment  = "prod"
project_name = "three-service-mesh"
vpc_cidr     = "10.30.0.0/16"
cluster_size = "large"

single_nat_gateway           = false
enable_ssm_bastion           = true
eks_endpoint_public_access   = false
log_retention_days           = 90
cluster_log_types            = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
flow_log_traffic_type        = "ALL"
enable_guardduty_eks_runtime = true
