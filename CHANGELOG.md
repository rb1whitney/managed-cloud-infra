# Changelog

## [Unreleased]
- `enable_cross_cloud`: keyless access and mutual TLS between the EKS and GKE clusters, tested by `bin/xcloud_mtls.py`.
- `enable_binauthz_enforcement` (GCP) and `enable_account_baseline` (AWS).
- GKE nodes no longer run with Editor (`restrict_default_node_account` in `workspaces/gcp-bootstrap`).
- CI runs the offline Terraform tests.

## [0.1.0] - 2026-06-07
- Initial structural refactor.
- Implementation of agentic swarm skills.
- Basic IaC modularization.
