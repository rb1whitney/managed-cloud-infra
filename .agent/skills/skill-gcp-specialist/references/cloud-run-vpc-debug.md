# Cloud Run VPC Connector Debugging
## Principle
Connectivity to internal GKE services requires a Serverless VPC Access Connector.
## Troubleshooting
- Connectivity Test: `gcloud compute networks subnets list --network <vpc>`
- Egress/Ingress checks for the connector's subnet range.
