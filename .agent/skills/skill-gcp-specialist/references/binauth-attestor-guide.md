# Binary Authorization Attestor Guide
## Principle
Every image must be signed by a trusted authority.
## Workflow
1. CI (Cloud Build) generates signature.
2. Attestation created in Artifact Analysis.
3. BinAuth Admission Controller verifies attestation.
