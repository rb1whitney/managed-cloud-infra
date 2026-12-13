# edge-gateway

Go HTTP edge/BFF service for the 3-service Istio mesh (`edge-gateway` -> `cloud-boot-app` + `audit-service`).

## Endpoints
- `GET /healthz`, `GET /readyz`: Kubernetes probes
- `GET /metrics`: Prometheus metrics
- `GET /api/overview`: Aggregates `cloud-boot-app` + `audit-service` health and secret status
- `POST /api/events`: Forwards audit events to `audit-service`

## Environment Variables
- `PORT` (default `8080`)
- `CLOUD_BOOT_URL`, `AUDIT_SERVICE_URL`
- `EDGE_API_KEY` (injected via ESO `ExternalSecret`)
