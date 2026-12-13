# Fleet Infrastructure GitOps Layout

This repository follows the **Platform Engineering Blueprint** and **Pure GitOps Design Standard**.

## Layout

- `clusters/`: Cluster-specific bootstrap settings (Staging/Production).
- `infrastructure/`: Shared cluster-wide tools (Traefik, Cert-Manager, External Secrets).
- `apps/`: Business application manifests (Base and Overlays).

## Usage

1. Bootstrap the cluster using Terraform (EKS Blueprints).
2. Point Argo CD to the `clusters/` directory for the target environment.
3. Infrastructure controllers will be deployed automatically via the App-of-Apps pattern.
