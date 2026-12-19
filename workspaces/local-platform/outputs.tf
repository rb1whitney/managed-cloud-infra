output "releases" {
  description = "Chart version of each platform release"
  value = merge(
    { for k, r in helm_release.foundation : k => r.version },
    { for k, r in helm_release.apps : k => r.version },
    { kargo = helm_release.kargo.version },
  )
}
