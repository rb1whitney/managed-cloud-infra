# 02: Admin Guide

## Operational Requirements
- **Terraform**: v1.5+ installed in the environment.
- **Task**: `task` CLI tool (taskfile.dev).
- **Credentials**:
  - AWS: Active IAM role for assuming administrative tasks.
  - GCP: ADC configured with appropriate project access.

## Managing Workspaces
To manage infrastructure, use the `task` CLI:
1. **Initialize**: `task init`
2. **Validate**: `task validate`
3. **Plan**: `task plan`
4. **Apply**: `task apply`

## State Management
State is managed via remote backend (S3 for AWS, GCS for GCP). State locking is strictly required (DynamoDB for AWS).
- **Backend Configuration**: Backend definitions are strictly separated by environment in `workspaces/<provider>/backend.tf`.
- **Authentication**: You must authenticate locally before running plans. Use `gcloud auth application-default login` for GCP or `aws sso login` / `aws-vault` for AWS.
- **Access Policies**: Ensure appropriate access policies exist in the backend bucket to allow for consistent state access across CI/CD and local environments.
