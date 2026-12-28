# Changelog

## [Unreleased]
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
