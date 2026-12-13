# AWS IAM Hardening Guide

## Overview
IAM serves as the fundamental security perimeter for all AWS infrastructure. In a containerized environment (EKS), managing IAM is complex due to the interplay between Node IAM roles and Pod-level IAM roles (IRSA). Static credentials are the leading cause of compromise and must be strictly prohibited. This guide details the implementation of OIDC-based identity for EKS and strict policy enforcement for service accounts.

## Core Principles
1. **Never use static credentials in IaC**: AWS Access Keys committed to version control are compromised within seconds of being pushed to a repository. Always use IAM Roles for Service Accounts (IRSA).
2. **Policy Scoping (Least Privilege)**: Policies must be scoped to the absolute minimum action set required for the specific workload. Replace `Resource: "*"` with specific ARNs to minimize the blast radius of a compromised identity.
3. **Condition-Based Access**: Enforce `aws:SourceVpc`, `aws:PrincipalTag`, and `aws:RequestedRegion` to prevent cross-account, cross-VPC, or unauthorized-region access.

## Implementation Workflow (IRSA)
To deploy an IRSA-enabled workload, follow these steps:
1. Create a dedicated OIDC-backed IAM Role.
2. Define a trust relationship policy that scopes the OIDC provider to the specific K8s namespace and ServiceAccount name. This ensures that only the intended pod in your cluster can assume the role.
3. Annotate the Kubernetes ServiceAccount with the IAM role ARN.
4. Verify deployment using `aws iam simulate-principal-policy` to ensure no wildcard actions remain in the inherited effective policy.
5. Monitor for `AccessDenied` events in CloudTrail to identify policy gaps.

## Failure Scenarios & Remediation
- **Scenario**: Pod receives `403 Access Denied`.
  - **Audit**: Verify `eks describe-cluster` issuer URL matches the IAM trust policy OIDC provider.
  - **Diagnose**: Run `kubectl describe sa <sa-name>` to check for annotation drift.
  - **Remediate**: Apply the correct IAM role ARN to the ServiceAccount annotation and restart the pod to re-project the token.

- **Scenario**: Unauthorized IAM role usage.
  - **Audit**: Review CloudTrail for `AssumeRoleWithWebIdentity` events where the `sub` field in the token does not match the expected `system:serviceaccount` principal.
  - **Diagnose**: Correlate events with the EKS cluster audit logs (log-stream `api`) to identify the exact pod triggering the assumption.
  - **Remediate**: Terminate the pod, rotate the IAM role, and re-bind with stricter IAM conditions (e.g., source VPC constraint).

## Advanced Auditing
Regularly execute the following for compliance:
- Identify policies with administrative privileges (e.g., `iam:*`, `*`): `aws iam list-policies --scope Local --query 'Policies[?PolicyName==`AdministratorAccess`]'`
- Audit role trust policies for overly permissive OIDC principals: `aws iam list-roles --query 'Roles[].RoleName' | xargs -I {} aws iam get-role --role-name {} --query 'Role.AssumeRolePolicyDocument'`

The goal is to maintain a zero-static-credential environment where identity is tied strictly to the cluster's cryptographic identity provider, and permissions are contextually validated by IAM conditions at runtime.
