output "argocd_application_name" {
  description = "Name of the ArgoCD application for the three services"
  value       = kubernetes_manifest.three_service_mesh_argocd_app.object.metadata.name
}

output "metadata_configmap" {
  description = "Name of the ConfigMap with the mesh metadata"
  value       = kubernetes_config_map_v1.three_service_mesh_meta.metadata[0].name
}
