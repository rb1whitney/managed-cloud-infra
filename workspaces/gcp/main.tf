module "gcp_composition" {
  source                   = "../../compositions/gcp"
  project_name             = var.project_name
  environment              = var.environment
  gcp_region               = var.gcp_region
  project_id               = var.gcp_project_id
  network_id               = var.network_id
  subnetwork_id            = var.subnetwork_id
  kms_key_id               = var.kms_key_id
  subnet_cidr              = var.subnet_cidr
  pod_cidr                 = var.pod_cidr
  service_cidr             = var.service_cidr
  deletion_protection      = var.deletion_protection
  enable_private_endpoint  = var.enable_private_endpoint
  enable_kubernetes_addons = false
  master_authorized_cidrs  = var.master_authorized_cidrs
}
