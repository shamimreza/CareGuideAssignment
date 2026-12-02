output "instance_id" {
  description = "EC2 instance ID (used by AWS SSM deployments)."
  value       = aws_instance.app.id
}

output "instance_public_ip" {
  description = "Public IPv4 address of the EC2 instance."
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "Public URL for the deployed web service."
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}"
}

output "security_group_id" {
  description = "ID of the application security group."
  value       = aws_security_group.app.id
}

output "ecr_repository_url" {
  description = "Amazon ECR repository URL."
  value       = aws_ecr_repository.app.repository_url
}

output "cloudwatch_log_group_name" {
  description = "CloudWatch Logs group receiving container logs."
  value       = aws_cloudwatch_log_group.app.name
}

output "iam_instance_profile_name" {
  description = "IAM instance profile attached to the EC2 instance."
  value       = aws_iam_instance_profile.ec2.name
}

output "github_oidc_deploy_role_arn" {
  description = "GitHub Actions OIDC IAM role ARN (empty when github_repository is unset)."
  value       = try(aws_iam_role.github_deploy[0].arn, "")
}
