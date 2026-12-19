locals {
  # Run bin/fetch_istio_charts.sh first
  istio_charts = "${path.module}/.charts/istio-1.30.8"
}

resource "helm_release" "argocd" {
  count            = var.install_argocd ? 1 : 0
  name             = "argo"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "7.3.4"
  namespace        = "argocd"
  create_namespace = true
  wait             = true
}

resource "helm_release" "istio_base" {
  name             = "istio-base"
  chart            = "${local.istio_charts}/base"
  version          = "1.30.8"
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
}

# Sets up pod traffic redirection on the node. Without it every pod gets an istio-init container that
# needs NET_ADMIN, which the namespace's "restricted" Pod Security level rejects.
resource "helm_release" "istio_cni" {
  name      = "istio-cni"
  chart     = "${local.istio_charts}/istio-cni"
  version   = "1.30.8"
  namespace = "istio-system"
  wait      = true

  set {
    name  = "global.platform"
    value = "k3s"
  }

  depends_on = [helm_release.istio_base]
}

resource "helm_release" "istiod" {
  name      = "istiod"
  chart     = "${local.istio_charts}/istio-control/istio-discovery"
  version   = "1.30.8"
  namespace = "istio-system"
  wait      = true

  set {
    name  = "meshConfig.accessLogFile"
    value = "/dev/stdout"
  }
  set {
    name  = "pilot.cni.enabled"
    value = "true"
  }

  depends_on = [helm_release.istio_cni]
}

resource "helm_release" "istio_gateway" {
  name      = "istio-gateway"
  chart     = "${local.istio_charts}/gateway"
  version   = "1.30.8"
  namespace = "istio-system"
  wait      = true

  set {
    name  = "service.type"
    value = "LoadBalancer"
  }
  set {
    name  = "labels.istio"
    value = "gateway"
  }

  depends_on = [helm_release.istiod]
}

resource "helm_release" "external_secrets" {
  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = "2.5.0"
  namespace        = "external-secrets"
  create_namespace = true
  wait             = true
}

resource "helm_release" "openbao" {
  name             = "openbao"
  repository       = "https://openbao.github.io/openbao-helm"
  chart            = "openbao"
  version          = "0.28.3"
  namespace        = "openbao"
  create_namespace = true
  wait             = true

  set {
    name  = "server.dev.enabled"
    value = "true"
  }
  set {
    name  = "server.dev.devRootToken"
    value = "root-dev-token"
  }
  set {
    name  = "ui.enabled"
    value = "true"
  }
}

resource "kubernetes_job_v1" "openbao_bootstrap" {
  metadata {
    name      = "openbao-bootstrap"
    namespace = "openbao"
  }

  spec {
    template {
      metadata {}
      spec {
        restart_policy = "OnFailure"
        container {
          name    = "bootstrap"
          image   = "quay.io/openbao/openbao:2.7.3"
          command = ["/bin/sh", "-c"]
          args = [
            <<-EOF
              set -e
              export BAO_ADDR="http://openbao.openbao.svc.cluster.local:8200"
              export BAO_TOKEN="root-dev-token"
              until bao status >/dev/null 2>&1; do sleep 2; done
              bao secrets enable -path=kv kv-v2 2>/dev/null || true
              bao auth enable kubernetes 2>/dev/null || true
              bao write auth/kubernetes/config \
                kubernetes_host="https://kubernetes.default.svc:443" \
                kubernetes_ca_cert=@/var/run/secrets/kubernetes.io/serviceaccount/ca.crt
              printf 'path "kv/data/*" {\n  capabilities = ["read"]\n}\n' | bao policy write eso-read -
              bao write auth/kubernetes/role/eso-role \
                bound_service_account_names=external-secrets \
                bound_service_account_namespaces=external-secrets \
                policies=eso-read \
                ttl=1h
              # Secret values are not set here: run bin/generate_secrets.py local after apply
            EOF
          ]
        }
      }
    }
    backoff_limit = 4
  }

  wait_for_completion = true
  timeouts {
    create = "3m"
  }

  depends_on = [helm_release.openbao, helm_release.external_secrets]
}

resource "kubernetes_namespace_v1" "cloud_boot_app" {
  metadata {
    name = "cloud-boot-app"
    labels = {
      # Same labels as the GitOps base, so Terraform and ArgoCD do not undo each other
      "istio-injection"                    = "enabled"
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

resource "kubernetes_config_map_v1" "three_service_mesh_meta" {
  metadata {
    name      = "three-service-mesh-terraform-meta"
    namespace = kubernetes_namespace_v1.cloud_boot_app.metadata[0].name
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }

  data = {
    environment  = "local"
    mesh         = "istio"
    secret_store = "openbao-local"
    gitops_repo  = var.gitops_repo_url
    gitops_path  = "gitops-platform/fleet/apps/overlays/local"
  }
}

resource "kubernetes_manifest" "three_service_mesh_argocd_app" {
  manifest = {
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    metadata = {
      name      = "three-service-mesh-local"
      namespace = "argocd"
      finalizers = [
        "resources-finalizer.argocd.argoproj.io"
      ]
    }
    spec = {
      project = "default"
      source = {
        repoURL        = var.gitops_repo_url
        targetRevision = "HEAD"
        path           = "gitops-platform/fleet/apps/overlays/local"
      }
      destination = {
        server    = "https://kubernetes.default.svc"
        namespace = kubernetes_namespace_v1.cloud_boot_app.metadata[0].name
      }
      syncPolicy = {
        automated = {
          prune    = true
          selfHeal = true
        }
        syncOptions = [
          "CreateNamespace=true"
        ]
      }
    }
  }

  depends_on = [
    helm_release.argocd,
    helm_release.istio_gateway,
    kubernetes_job_v1.openbao_bootstrap,
  ]
}
