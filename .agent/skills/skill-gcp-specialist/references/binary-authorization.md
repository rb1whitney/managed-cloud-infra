# Binary Authorization Production Guide

## Principle
Only signed images can be deployed. This prevents unauthorized/malicious images from running.

## Implementation Workflow
1. **Create Attestor**: `gcloud container binauthz attestors create <attestor-name> --attestation-authority-note=<note> ...`
2. **Configure Policy**: Set `evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"` in Terraform.
3. **Attestation**: Integrate `gcloud beta container binauthz attestations create` into the CI/CD pipeline (Cloud Build).

## Diagnostics
- **Check Status**: `gcloud container clusters describe <cluster> --format="value(binaryAuthorization)"`
