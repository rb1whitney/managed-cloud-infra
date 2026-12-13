variable "kubeconfig_path" {
  description = "Path to kubeconfig for local k3s cluster"
  type        = string
  default     = "~/.kube/config"
}

variable "gitops_repo_url" {
  description = "GitOps repository URL for ArgoCD"
  type        = string
  default     = "https://github.com/rb1whitney/managed-cloud-infra.git"
}

variable "install_argocd" {
  description = "Install ArgoCD Helm release (set true on brand-new k3s cluster)"
  type        = bool
  default     = false
}
