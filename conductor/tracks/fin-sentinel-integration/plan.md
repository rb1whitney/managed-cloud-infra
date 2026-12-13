# Implementation Plan: Fin-Sentinel Integration

## 🔍 Analysis & Context
*   **Objective**: Port Fin-Sentinel governance and monitoring standards to managed-cloud-infra via reusable modules and root orchestration.
*   **Affected Files**:
    - `projects/managed-cloud-infra/2hour-kubernetes/modules/monitoring-sre/` (New)
    - `projects/managed-cloud-infra/2hour-kubernetes/modules/finops-governance/` (New)
    - `projects/managed-cloud-infra/terraform/main.tf` (Update)
    - `projects/managed-cloud-infra/2hour-kubernetes/tests/fin_sentinel_compliance.rego` (New)
*   **Key Dependencies**: Terraform AWS/GCP Providers, OPA (Rego) for policy testing.
*   **Risks/Edge Cases**: Multi-cloud dashboard parity, regional budget enforcement across different billing models.

## 📋 Micro-Step Checklist
- [x] Phase 1: Characterization (TDD)
  - [x] Step 1.1: Create `fin_sentinel_compliance.rego` for Golden Signal and Budget policy enforcement.
- [x] Phase 2: Module Development
  - [x] Step 2.1: Develop `monitoring-sre` module (AWS CloudWatch / GCP Monitoring dashboards).
  - [x] Step 2.2: Develop `finops-governance` module (AWS Budgets / GCP Budgets and regional constraints).
- [x] Phase 3: Root Orchestration
  - [x] Step 3.1: Update root `main.tf` to instantiate new modules.
  - [x] Step 3.2: Map runbook triggers to alert ARNs in `sre-monitoring.tf`.
- [x] Phase 4: Verification
  - [x] Step 4.1: Run `terraform validate` and `opa test`.

## 📝 Step-by-Step Implementation Details

### Phase 1: Characterization (TDD)
1. **Step 1.1 (Policy Harness)**: Define OPA rules to ensure all compositions include monitoring and budget resources.
    *   **Target File**: `projects/managed-cloud-infra/2hour-kubernetes/tests/fin_sentinel_compliance.rego`
    *   **Test Cases**:
        - Deny if `aws_cloudwatch_dashboard` is missing in AWS compositions.
        - Deny if `aws_budgets_budget` is missing.
        - Deny if `google_monitoring_dashboard` is missing in GCP compositions.

### Phase 2: Module Development
1. **Step 2.1 (Monitoring Module)**: Create reusable monitoring resources.
    *   **Target File**: `projects/managed-cloud-infra/2hour-kubernetes/modules/monitoring-sre/main.tf`
    *   **Exact Change**: Implement Golden Signal dashboards (Latency, Traffic, Errors, Saturation).
2. **Step 2.2 (FinOps Module)**: Create governance resources.
    *   **Target File**: `projects/managed-cloud-infra/2hour-kubernetes/modules/finops-governance/main.tf`
    *   **Exact Change**: Implement budget alerts and regional IAM/Policy constraints.

### Phase 3: Root Orchestration
1. **Step 3.1 (Root Integration)**: Connect modules to the main orchestrator.
    *   **Target File**: `projects/managed-cloud-infra/terraform/main.tf`
    *   **Exact Change**: Add `module "monitoring"` and `module "governance"` blocks.
2. **Step 3.2 (Alert Mapping)**: Link alerts to runbooks.
    *   **Target File**: `projects/managed-cloud-infra/terraform/sre-monitoring.tf`
    *   **Exact Change**: Configure SNS/PubSub topics with tags pointing to `runbooks/` documentation.

### Phase 4: Verification
1. **Step 4.1 (Validation)**:
    *   **Action**: `terraform validate && opa test projects/managed-cloud-infra/2hour-kubernetes/tests/`
    *   **Success**: Zero validation errors and all policy tests pass.

## ✅ Success Criteria
1. Reusable `monitoring-sre` and `finops-governance` modules exist.
2. Root `main.tf` orchestrates these modules for both AWS and GCP.
3. OPA policies enforce the presence of these modules in all future compositions.
