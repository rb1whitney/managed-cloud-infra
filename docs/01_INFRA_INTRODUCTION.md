# 01: Infrastructure Introduction

## Overview
Managed Cloud Infrastructure (managed-cloud-infra) is the core IaC engine for provisioning and maintaining multi-cloud (AWS/GCP) resources in a modular, secure, and automated manner. It follows the factory's unified agentic architecture.

## Design Philosophy
- **Workspace-Based Modularity**: Isolation of cloud provider configurations (`aws/`, `gcp/`).
- **GitOps-Driven Platform**: Deploys ArgoCD as the central bootstrap engine. All platform components (Ingress, Secrets, Apps) are managed declaratively via Git.
- **App-of-Apps Pattern**: Employs a professional Helm-based Root Chart (`gitops-platform/`) to dynamically generate `Application` manifests via an `enabledApps` array. This provides a clean, DRY architecture for infrastructure management.
- **Provider Chaining**: Seamless handoff from Terraform (Infrastructure) to ArgoCD (Platform) using the declarative `argocd_application` resource, pointing to the Root Chart.
- **Policy as Code**: Enforcement of security and compliance policies via TFLint and CI validation.
- **Unified Orchestration**: All lifecycle operations are managed through `Taskfile.yml`.
- **Least Privilege**: Provider configurations utilize `assume_role` and granular service accounts.

## The Engineer Experience: Why you'll love it
- **Fast Feedback**: No waiting for CI. Run `task validate` locally to catch 99% of errors in seconds.
- **Modular Confidence**: Change an AWS networking module without worrying about your GCP GKE cluster. The blast radius is physically isolated.
- **One Command to Rule Them All**: Forget complex `terraform init -backend-config=...` commands. `task` handles the mapping.
- **Safety by Default**: Every `apply` is preceded by an automated security audit. We don't let you deploy insecure code.

## Core Stack
- **Terraform**: v1.5+
- **Task**: Taskfile-based orchestration
- **Security**: Pre-commit hooks for TFLint, Trivy, and Gitleaks
