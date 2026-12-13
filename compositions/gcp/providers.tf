provider "kubernetes" {
  host                   = "https://${module.gcp_infra.cluster_endpoint}"
  token                  = data.google_client_config.default.access_token
  cluster_ca_certificate = base64decode(module.gcp_infra.cluster_ca_certificate)
}

provider "helm" {
  kubernetes = {
    host                   = "https://${module.gcp_infra.cluster_endpoint}"
    token                  = data.google_client_config.default.access_token
    cluster_ca_certificate = base64decode(module.gcp_infra.cluster_ca_certificate)
  }
}

provider "argocd" {
  server_addr = "argocd-server.argocd.svc.cluster.local:443"
  insecure    = false
}
