output "state_bucket_name" {
  value = aws_s3_bucket.tfstate.id
}

output "deployer_role_arn" {
  value = aws_iam_role.deployer.arn
}

output "aws_region" {
  value = var.aws_region
}
