terraform {
  required_version = ">= 1.11.0"
  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 5.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.26" }
    helm       = { source = "hashicorp/helm", version = ">= 2.12" }
    argocd     = { source = "oboukili/argocd", version = "~> 6.0" }
  }
}
