provider "kubernetes" {
  host                   = module.aws_infra.cluster_endpoint
  cluster_ca_certificate = base64decode(module.aws_infra.cluster_ca_certificate)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    args        = ["eks", "get-token", "--cluster-name", module.aws_infra.cluster_name]
    command     = "aws"
  }
}

provider "helm" {
  kubernetes = {
    host                   = module.aws_infra.cluster_endpoint
    cluster_ca_certificate = base64decode(module.aws_infra.cluster_ca_certificate)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      args        = ["eks", "get-token", "--cluster-name", module.aws_infra.cluster_name]
      command     = "aws"
    }
  }
}

provider "argocd" {
  server_addr = "argocd-server.argocd.svc.cluster.local:443"
  insecure    = false
}
