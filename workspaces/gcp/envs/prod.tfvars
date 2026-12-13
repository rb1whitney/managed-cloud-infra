gcp_region      = "us-central1"
env             = "prod"
project_name    = "nit-fabric-prod"
project_id      = "nit-fabric-prod-67890"
billing_account = "012345-6789AB-CDEF01"
vpc_cidr_gcp    = "10.30.0.0/16"

gke_min_nodes    = 3
gke_max_nodes    = 10
gke_machine_type = "e2-standard-4"
gke_spot         = false
enable_private_endpoint = true
