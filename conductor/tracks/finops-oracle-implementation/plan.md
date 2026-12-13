# Implementation Plan: FinOps Oracle Implementation (Multi-Cloud)

## 🔍 Analysis & Context
*   **Objective**: Implement multi-cloud cost ingestion (GCP BigQuery) and automated "Ghost" resource detection with PR generation.
*   **Affected Files**:
    - `terraform/gcp/billing.tf` (New: BigQuery Export Setup)
    - `bin/finops/ghost_hunter.py` (New: Ghost Detection Logic)
    - `bin/finops/pr_generator.py` (New: Automated Decommissioning)
*   **Key Dependencies**: GCP BigQuery, Gemini Pro (Vertex AI), GitHub CLI (`gh`).
*   **Risks/Edge Cases**: False positives in ghost detection (deleting active resources), BigQuery query costs, cross-cloud IAM permissions.

## 📋 Micro-Step Checklist
- [ ] Phase 1: Characterization (Tests)
  - [ ] Step 1.1: Define Ghost Detection Unit Tests (Pytest)
  - [ ] Step 1.2: Define PR Generation Integration Tests
- [x] Phase 2: Implementation
  - [x] Step 2.1: GCP Billing Ingestion (BigQuery)
  - [x] Step 2.2: Multi-cloud Ghost Detection Logic
  - [x] Step 2.3: Automated Decommissioning PR Generator
- [ ] Phase 3: Verification
  - [x] Step 3.1: Verify BigQuery connectivity (Terraform Validate Success)
  - [ ] Step 3.2: Dry-run Ghost Detection on Dev environment

## 📝 Step-by-Step Implementation Details

### Phase 1: Characterization (Tests)
1. **Step 1.1 (Ghost Detection)**: Create test cases for identifying idle resources.
    *   **Target File**: `tests/finops/test_ghost_hunter.py`
    *   **Test Cases**: Identify unattached EBS volumes, idle GCE instances (0% CPU for 7 days).

2. **Step 1.2 (PR Generation)**: Verify `gh` integration for creating decommissioning PRs.
    *   **Target File**: `tests/finops/test_pr_generator.py`
    *   **Test Cases**: Verify PR body contains cost savings estimate and resource list.

### Phase 2: Implementation
1. **Step 2.1 (GCP Billing)**: Configure BigQuery dataset and export for billing data.
    *   **Target File**: `terraform/gcp/billing.tf`
    *   **Exact Change**: Define `google_bigquery_dataset` and `google_billing_account_dataset_alignment`.

2. **Step 2.2 (Ghost Hunter)**: Implement logic to query BigQuery and Athena for idle resources.
    *   **Target File**: `bin/finops/ghost_hunter.py`
    *   **Exact Change**: Use Gemini Pro to analyze usage patterns and flag "ghosts".

3. **Step 2.3 (PR Generator)**: Automate the creation of Terraform-removal PRs.
    *   **Target File**: `bin/finops/pr_generator.py`
    *   **Exact Change**: Script that runs `sed` or `terraform state rm` (safely) and opens a PR.

### Phase 3: Verification
1. **Step 3.1 (Harness Validation)**:
    *   **Action**: Run `pytest tests/finops/`
    *   **Success**: Logic correctly identifies mock ghost resources.

## ✅ Success Criteria
1. GCP Billing data is flowing into BigQuery.
2. `ghost_hunter.py` identifies at least 3 types of waste (Idle Compute, Orphaned Storage, Unused IPs).
3. `pr_generator.py` successfully creates a draft PR in GitHub.
