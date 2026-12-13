# GCP Advanced Infrastructure Management: Deep-Dive

## 1. GKE Autopilot & Operations
**Do:**
- Define granular resource requests and limits in pod specs to prevent resource waste.
- Use maintenance windows to prevent unplanned disruption during GKE control plane upgrades.
- Monitor project-level quotas continuously using Cloud Monitoring.
**Don't:**
- Over-allocate resource requests in Autopilot, causing inefficient cluster packing.
- Ignore node version management; stay within supported GKE release channels.
- Use default Compute Engine service accounts for workload access.

## 2. Security & Compliance
**Do:**
- Enforce Binary Authorization using `PROJECT_SINGLETON_POLICY_ENFORCE`.
- Map KSA to GSA explicitly; enforce IAM conditions on bindings to restrict impersonation scope.
- Enforce `restricted` Pod Security Admission (PSA) profiles for all production workloads.
**Don't:**
- Deploy images that are not signed by a verified Attestor in BinAuth.
- Grant `allUsers` IAM access to any Cloud Run service or GKE load balancer.
- Bypass VPC Service Controls for sensitive GKE/Cloud Run workloads.

## 3. Networking & Connectivity
**Do:**
- Utilize Private Service Connect (PSC) for secure internal service publishing.
- Enforce Hierarchical Firewall Policies across the GCP folder structure for global consistency.
- Standardize on Internal Load Balancing (ILB) for microservice communication.
**Don't:**
- Rely on VPC peering for large-scale, cross-cluster service mesh networking.
- Expose Cloud Run services directly to the public internet without IAP or Cloud Armor.
- Allow overlapping IP ranges when designing shared VPC subnets.

## 4. Observability & Auditing
**Do:**
- Route Cloud Audit Logs to BigQuery for long-term forensic analysis.
- Enable Cloud Trace for distributed request tracing across microservices.
- Enable GKE Usage Metering to export data to BigQuery for FinOps analysis.
**Don't:**
- Run production clusters without centralized, sink-based log aggregation.
- Ignore cluster event stream anomalies in Cloud Monitoring.
- Neglect to alert on unexpected service account permission changes in IAM.

## 5. Failure & Recovery
**Do:**
- Utilize GKE Backup for cluster state migration and recovery.
- Regularly validate node pool autoscaling behavior using diagnostic scripts.
- Document and test GKE cluster backup and disaster recovery processes.
**Don't:**
- Deploy to production without an established cluster backup/recovery strategy.
- Neglect to verify container provenance/attestations after incident resolution.
- Ignore Cloud Run VPC connector utilization metrics until connectivity failures occur.
