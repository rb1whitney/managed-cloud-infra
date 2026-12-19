gcp_project_id = "your-gcp-project-id"
gcp_region     = "us-central1"
environment    = "dev"
project_name   = "three-service-mesh"
subnet_cidr    = "10.20.0.0/24"
pod_cidr       = "10.100.0.0/16"
service_cidr   = "10.101.0.0/16"

# =============================================================================
# AI Temporal Workload Testing Toggles (all false by default)
# Flip to true only when stress-testing AI Temporal workloads on GKE Autopilot.
# For ephemeral stress runs, also set deletion_protection = false before destroy.
# =============================================================================

# Required for testing AI Temporal workloads against managed Cloud SQL Postgres
# (leave false to use cheaper in-cluster Postgres on standard-rwo PVC)
enable_temporal_cloudsql = false

# Required for testing AI Temporal workloads with Step 7 multi-worker shared artifacts
enable_temporal_artifacts_bucket = false

# Required for testing AI Temporal workloads when Binary Authorization blocks temporalio/* images
enable_temporal_binauthz_allowlist = false

# Required for testing AI Temporal workloads with Cloud Monitoring + GMP stress dashboard
enable_temporal_observability = false
