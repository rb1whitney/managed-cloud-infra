# Admission Controller Latency Debugging
## Principle
Webhook latency adds to every API request.
## Analysis
- Use `apiserver_admission_webhook_admission_duration_seconds_summary` metrics.
- Identify slow webhooks and optimize or ignore.
