# audit-service

Python HTTP audit service for the 3-service Istio mesh, HMAC-signing events using `AUDIT_SIGNING_KEY` from ESO.

## Endpoints
- `GET /healthz`, `GET /readyz`: Kubernetes probes
- `GET /metrics`: Prometheus metrics
- `GET /events`, `POST /events`: Read/record signed audit events

## Environment Variables
- `PORT` (default `8000`)
- `AUDIT_SIGNING_KEY` (injected via ESO `ExternalSecret`)
