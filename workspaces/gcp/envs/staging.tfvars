gcp_project_id = "your-gcp-project-id"
gcp_region     = "us-central1"
environment    = "staging"
subnet_cidr    = "10.10.0.0/24"
pod_cidr       = "10.100.0.0/16"
service_cidr   = "10.101.0.0/16"

# Applications: read by the scripts and manifests through the deployment output
services              = ["edge-gateway", "cloud-boot-app", "audit-service"]
image_tag             = "v0.1.0"
app_components        = ["sizes/medium"]
platform_values_files = ["values-gcp-staging.yaml"]

# PostgreSQL for cloud-boot-app
database = {
  instance_type       = "db-custom-1-3840"
  high_availability   = false
  backup_days         = 7
  deletion_protection = true
}
