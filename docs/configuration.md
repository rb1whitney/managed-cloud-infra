# Configuration

Every name of a deployment is set in tfvars. Scripts and manifests do not build names; they read them back from Terraform.

| File | Sets |
|---|---|
| `config/project.tfvars` | `project_name`, for every workspace |
| `workspaces/<cloud>/envs/<env>.tfvars` | environment, region, network, size, services, image tag |

```text
tfvars -> terraform apply -> output "deployment" -> bin/deployment.py -> scripts, Helm values, Kubernetes manifests
```

```bash
python3 bin/deployment.py aws                  # every name, as shell exports
python3 bin/deployment.py aws store_prefix    # one value
```

Set `ENV` to have the scripts refuse a Terraform state that is on another environment.

## Run it under your own name

Edit `project_name` in `config/project.tfvars` before the first apply. On a running deployment this renames, and so replaces, nearly every resource.

## Add an environment

Copy an existing `workspaces/<cloud>/envs/<env>.tfvars` to a new name and edit it. No manifest or script changes:

- `app_components`: folders under `gitops-platform/fleet/apps/components` to add, such as `sizes/medium`, `zone-spread`. `postgres` is for the local cluster and is refused here
- `database`: size, failover, days of backups and deletion protection of the PostgreSQL instance. Every AWS and GCP environment has one
- `platform_values_files`: Helm values files for the platform charts
- `image_tag`: tags cannot be overwritten, so a rebuild needs a new one

Use a separate Terraform state for each environment.

## Add a service

1. Add it to `services`: the build loops pick it up, and on AWS it gets a repository and a secret.
2. Add its manifests to `gitops-platform/fleet/apps/base/three-service-mesh`, with the image `localhost:5000/<service>:local` and the secret key `<service>`. The registry, tag and secret prefix are filled in for you.
3. Add its secret values to `config/secrets.json`.

## How the YAML gets its names

`bin/render_overlay.py <cloud>` prints the final manifests and changes no tracked file. It builds, in a temporary folder:

- `base/`: the services, the same everywhere
- `components/`: the options chosen in `app_components`
- `clouds/<cloud>/`: what differs per cloud, with Kustomize `replacements` that read a ConfigMap named `deployment`
- that ConfigMap, filled from the Terraform output. It is an input only and is never sent to the cluster

`overlays/aws` and `overlays/gcp` do the same with example values, so that anyone can build and check them. Do not apply them.

## ArgoCD

This repository is public, so real account and project IDs are not committed to it. To deploy with ArgoCD, commit the output of `bin/render_overlay.py` to a repository you own, then label and annotate the cluster's ArgoCD secret:

```yaml
metadata:
  labels:
    three-service-mesh/enabled: "true"
  annotations:
    three-service-mesh/repo-url: https://github.com/example/deployments.git
    three-service-mesh/path: aws-dev
```

`gitops-platform/fleet/clusters/three-service-mesh-applicationset.yaml` then creates the application `three-service-mesh-<cluster name>`. If the cluster is not named `aws` or `gcp`, pass that name to `bin/verify_deployment.py --argocd-app`, or the application is not checked.
