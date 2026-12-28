output "state_bucket_name" {
  description = "Bucket that holds the Terraform state"
  value       = aws_s3_bucket.tfstate.id
}

output "deployer_role_arn" {
  description = "Role Terraform assumes to deploy the cluster workspaces"
  value       = aws_iam_role.deployer.arn
}

output "aws_region" {
  description = "Region the bootstrap resources are in"
  value       = var.aws_region
}
