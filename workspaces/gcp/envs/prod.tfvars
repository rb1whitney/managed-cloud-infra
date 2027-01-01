# Never deployed. Autopilot picks and scales the nodes, so there are no node settings here.
gcp_project_id = "your-gcp-project-id"
gcp_region     = "us-central1"
environment    = "prod"
subnet_cidr    = "10.30.0.0/24"
pod_cidr       = "10.100.0.0/16"
service_cidr   = "10.101.0.0/16"

enable_private_endpoint = true

# Applications: read by the scripts and manifests through the deployment output
services              = ["edge-gateway", "cloud-boot-app", "audit-service"]
image_tag             = "v0.1.0"
app_components        = ["sizes/large"]
platform_values_files = ["values-gcp.yaml"]

# PostgreSQL for cloud-boot-app
database = {
  instance_type       = "db-custom-2-7680"
  high_availability   = true
  backup_days         = 30
  deletion_protection = true
}
