# S3 Security & Encryption

## Principle
S3 buckets must be encrypted at rest and block all public access.

## Implementation
- **Block Public Access**: Explicitly set block_public_acls = true, etc.
- **Encryption**: Enforce SSE-S3 or SSE-KMS (CMK preferred).

## Troubleshooting
- **Bucket Visibility Audit**: aws s3api get-public-access-block --bucket <name>
