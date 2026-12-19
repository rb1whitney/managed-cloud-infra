# Shared platform of the local k3s cluster. The mesh (Istio, ESO, OpenBao) stays in workspaces/local
# with its own state, so tearing the mesh down cannot take Gitea or the databases with it.
locals {
  foundation = {
    argo = {
      repository = "https://argoproj.github.io/argo-helm"
      chart      = "argo-cd"
      version    = "9.5.19"
      namespace  = "argocd"
      values     = ["argocd.yaml"]
    }
    cert-manager = {
      repository = "https://charts.jetstack.io"
      chart      = "cert-manager"
      version    = "v1.19.3"
      namespace  = "cert-manager"
      values     = ["cert-manager.yaml"]
    }
    crossplane = {
      repository = "https://charts.crossplane.io/stable"
      chart      = "crossplane"
      version    = "2.3.1"
      namespace  = "crossplane-system"
      values     = []
    }
    metallb = {
      repository = "https://metallb.github.io/metallb"
      chart      = "metallb"
      version    = "0.15.3"
      namespace  = "metallb-system"
      values     = []
    }
    postgres-operator = {
      repository = "https://opensource.zalando.com/postgres-operator/charts/postgres-operator"
      chart      = "postgres-operator"
      version    = "1.15.1"
      namespace  = "postgres-operator"
      values     = []
    }
  }

  # These need the foundation's CRDs plus the objects in manifests/
  apps = {
    gitea = {
      repository = "https://dl.gitea.com/charts/"
      chart      = "gitea"
      version    = "12.6.0"
      namespace  = "gitea"
      values     = ["gitea.yaml"]
    }
    victoria-metrics-k8s-stack = {
      repository = "https://victoriametrics.github.io/helm-charts"
      chart      = "victoria-metrics-k8s-stack"
      version    = "0.84.0"
      namespace  = "victoria-metrics-k8s-stack"
      values     = ["victoria-metrics-k8s-stack.yaml"]
    }
  }
}

resource "helm_release" "foundation" {
  for_each = local.foundation

  name             = each.key
  repository       = each.value.repository
  chart            = each.value.chart
  version          = each.value.version
  namespace        = each.value.namespace
  create_namespace = true
  values           = [for f in each.value.values : file("${path.module}/values/${f}")]

  lifecycle {
    prevent_destroy = true
  }
}

resource "helm_release" "apps" {
  for_each = local.apps

  name             = each.key
  repository       = each.value.repository
  chart            = each.value.chart
  version          = each.value.version
  namespace        = each.value.namespace
  create_namespace = true
  values           = [for f in each.value.values : file("${path.module}/values/${f}")]

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [helm_release.foundation]
}

resource "helm_release" "kargo" {
  name             = "kargo"
  repository       = "oci://ghcr.io/akuity/kargo-charts"
  chart            = "kargo"
  version          = "1.9.3"
  namespace        = "kargo"
  create_namespace = true
  values           = [file("${path.module}/values/kargo.yaml")]

  set_sensitive {
    name  = "api.adminAccount.passwordHash"
    value = var.kargo_admin_password_hash
  }
  set_sensitive {
    name  = "api.adminAccount.tokenSigningKey"
    value = var.kargo_token_signing_key
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [helm_release.foundation]
}
