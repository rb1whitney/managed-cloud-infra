# Changelog

## [Unreleased]
- **`cloud-boot-app` always uses a managed database on AWS and GCP.** Terraform makes a private RDS or Cloud SQL
  PostgreSQL 17 instance in every environment; before, all but AWS `dev` ran on an in-memory database. Set its size with
  `database` in tfvars, then run `bin/set_database_password.py` after `bin/generate_secrets.py`. The `postgres` pod is for
  the local cluster only.
  - **Running AWS `dev`:** the change removes the database pod. Its data is not copied; the old volume stays until deleted.
  - **Running GCP with `enable_temporal_cloudsql`:** the private connection is replaced, so destroy that database first.
- **Moved:** CloudTrail, GuardDuty, the S3 account block and the image allowlist from the cluster workspaces to the
  bootstrap workspaces. **If you have a running deployment, read "Moving from an earlier version" in
  `docs/cross_cloud.md` before the next apply:** without those steps it deletes the GuardDuty detector.
- `enable_cross_cloud`: keyless access and mutual TLS between the EKS and GKE clusters, tested by `bin/xcloud_mtls.py`.
- `enable_binauthz_enforcement` with a dry run (GCP); `enable_account_baseline` and
  `enable_s3_account_block` (AWS).
- `restrict_default_node_account` in `workspaces/gcp-bootstrap` takes Editor away from the account GKE nodes run as.
- CI runs the offline Terraform tests.
- Every variable and output has a description and sits in `variables.tf` or `outputs.tf`; CI checks this with TFLint.

## [0.1.0] - 2026-06-07
- Initial structural refactor.
- Implementation of agentic swarm skills.
- Basic IaC modularization.
