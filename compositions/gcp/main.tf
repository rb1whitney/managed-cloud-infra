module "gcp_infra" {
  source                             = "../../modules/gcp"
  project_name                       = var.project_name
  environment                        = var.environment
  region                             = var.gcp_region
  project_id                         = var.project_id
  network_id                         = var.network_id
  subnetwork_id                      = var.subnetwork_id
  kms_key_id                         = var.kms_key_id
  subnet_cidr                        = var.subnet_cidr
  pod_cidr                           = var.pod_cidr
  service_cidr                       = var.service_cidr
  deletion_protection                = var.deletion_protection
  enable_private_endpoint            = var.enable_private_endpoint
  master_authorized_cidrs            = var.master_authorized_cidrs
  enable_temporal_cloudsql           = var.enable_temporal_cloudsql
  enable_temporal_artifacts_bucket   = var.enable_temporal_artifacts_bucket
  enable_temporal_binauthz_allowlist = var.enable_temporal_binauthz_allowlist
  enable_temporal_observability      = var.enable_temporal_observability
  enable_cross_cloud                 = var.enable_cross_cloud
  cross_cloud_eks_issuer             = var.cross_cloud_eks_issuer
  cross_cloud_egress_ips             = var.cross_cloud_egress_ips
  reserve_nat_ip                     = var.reserve_nat_ip
  enable_binauthz_enforcement        = var.enable_binauthz_enforcement
  binauthz_dry_run                   = var.binauthz_dry_run
  binauthz_extra_images              = var.binauthz_extra_images
}

module "kubernetes_addons" {
  count  = var.enable_kubernetes_addons ? 1 : 0
  source = "../../modules/common/kubernetes-addons"

  cluster_name = module.gcp_infra.cluster_name
  environment  = var.environment
  domain       = var.domain

  irsa_arns = {
    openbaoWiEmail         = module.gcp_infra.openbao_wi_email
    externalSecretsWiEmail = module.gcp_infra.external_secrets_wi_email
    trivyOperatorWiEmail   = module.gcp_infra.trivy_operator_wi_email
  }

  depends_on = [module.gcp_infra]
}
