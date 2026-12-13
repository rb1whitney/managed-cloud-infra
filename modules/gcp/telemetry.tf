resource "google_logging_project_exclusion" "drop_health_probes" {
  name        = "${var.project_name}-${var.environment}-drop-probes"
  project     = var.project_id
  description = "Drop high-frequency K8s 200 OK healthz/readyz probe logs to stay within 50 GiB free tier"
  filter      = <<-EOT
    resource.type="k8s_container"
    AND NOT resource.labels.namespace_name=("openbao" OR "kube-system" OR "external-secrets" OR "trivy-system")
    AND jsonPayload.path =~ "^/(healthz|readyz)$"
    AND jsonPayload.response_code = 200
  EOT

  depends_on = [google_project_service.required]
}

resource "google_logging_metric" "istio_5xx_errors" {
  name        = "${var.project_name}_${var.environment}_istio_5xx_errors"
  project     = var.project_id
  description = "Counts HTTP 5xx responses from Envoy structured JSON access logs"
  filter      = <<-EOT
    resource.type="k8s_container"
    AND resource.labels.container_name="istio-proxy"
    AND jsonPayload.response_code >= 500
  EOT

  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    unit        = "1"
  }

  depends_on = [google_project_service.required]
}

resource "google_logging_metric" "eso_sync_failures" {
  name        = "${var.project_name}_${var.environment}_eso_sync_failures"
  project     = var.project_id
  description = "Counts External Secrets Operator synchronization errors"
  filter      = <<-EOT
    resource.type="k8s_container"
    AND resource.labels.namespace_name="external-secrets"
    AND severity>=ERROR
  EOT

  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    unit        = "1"
  }

  depends_on = [google_project_service.required]
}

resource "google_logging_metric" "k8s_oom_events" {
  name        = "${var.project_name}_${var.environment}_k8s_oom_events"
  project     = var.project_id
  description = "Counts container OOMKilled events in dev cluster"
  filter      = <<-EOT
    resource.type="k8s_pod"
    AND jsonPayload.reason="OOMKilling"
  EOT

  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    unit        = "1"
  }

  depends_on = [google_project_service.required]
}

resource "google_monitoring_alert_policy" "istio_5xx_alert" {
  project      = var.project_id
  display_name = "${var.project_name}-${var.environment}-istio-5xx"
  combiner     = "OR"

  conditions {
    display_name = "Istio 5xx rate > 5/min"
    condition_threshold {
      filter          = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.istio_5xx_errors.name}\" resource.type=\"k8s_container\""
      duration        = "60s"
      comparison      = "COMPARISON_GT"
      threshold_value = 5
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_RATE"
      }
    }
  }

  depends_on = [google_project_service.required]
}

resource "google_monitoring_dashboard" "mesh_overview" {
  project = var.project_id
  dashboard_json = jsonencode({
    displayName = "${var.project_name}-${var.environment} Mesh & Autopilot Overview"
    gridLayout = {
      columns = 2
      widgets = [
        {
          title = "Istio 5xx Errors (Log-Based Metric)"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.istio_5xx_errors.name}\" resource.type=\"k8s_container\""
                }
              }
            }]
          }
        },
        {
          title = "ESO Sync Failures"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.eso_sync_failures.name}\" resource.type=\"k8s_container\""
                }
              }
            }]
          }
        },
        {
          title = "Pod CPU Utilization (Autopilot Sizing)"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"kubernetes.io/container/cpu/core_usage_time\" resource.type=\"k8s_container\""
                }
              }
            }]
          }
        },
        {
          title = "Pod Memory Used Bytes (Autopilot Sizing)"
          xyChart = {
            dataSets = [{
              timeSeriesQuery = {
                timeSeriesFilter = {
                  filter = "metric.type=\"kubernetes.io/container/memory/used_bytes\" resource.type=\"k8s_container\""
                }
              }
            }]
          }
        }
      ]
    }
  })

  depends_on = [google_project_service.required]
}
