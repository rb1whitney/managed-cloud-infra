# Kubernetes Addons Module - Bootstrap via ArgoCD

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.26" }
    helm       = { source = "hashicorp/helm", version = ">= 3.0" }
    argocd     = { source = "oboukili/argocd", version = "~> 6.0" }
  }
}

# 1. ArgoCD Namespace
resource "kubernetes_namespace" "argocd" {
  metadata {
    name = "argocd"
  }
}

# 2. ArgoCD Helm Release
resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "7.3.4"
  namespace  = kubernetes_namespace.argocd.metadata[0].name

  set = [
    {
      name  = "server.service.type"
      value = "ClusterIP"
    }
  ]
}

# 3. Foundation Values ConfigMap (The Bridge)
# This allows ArgoCD to access IRSA ARNs provisioned by Terraform
resource "kubernetes_config_map" "foundation_values" {
  metadata {
    name      = "foundation-values"
    namespace = kubernetes_namespace.argocd.metadata[0].name
  }

  data = merge(
    {
      domain = var.domain
    },
    var.irsa_arns
  )
}

# 4. ArgoCD Root Application (Bootstrap)
resource "argocd_application" "root_bootstrap" {
  depends_on = [helm_release.argocd, kubernetes_config_map.foundation_values]

  metadata {
    name      = "gitops-foundation"
    namespace = kubernetes_namespace.argocd.metadata[0].name
  }

  spec {
    project = "default"
    source {
      repo_url        = var.foundation_repo_url
      target_revision = "HEAD"
      path            = "gitops-platform"

      helm {
        values = yamlencode({
          global = {
            domain = var.domain
          }
          foundation = var.irsa_arns
        })
      }
    }
    destination {
      server    = "https://kubernetes.default.svc"
      namespace = kubernetes_namespace.argocd.metadata[0].name
    }
    sync_policy {
      automated {
        prune     = true
        self_heal = true
      }
    }
  }
}
