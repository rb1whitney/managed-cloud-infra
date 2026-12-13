output "argocd_application_name" {
  value = kubernetes_manifest.three_service_mesh_argocd_app.object.metadata.name
}

output "metadata_configmap" {
  value = kubernetes_config_map_v1.three_service_mesh_meta.metadata[0].name
}
