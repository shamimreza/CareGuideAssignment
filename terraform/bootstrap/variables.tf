variable "aws_region" {
  description = "AWS region for the Terraform remote state bucket and lock table."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project prefix used for remote state resources."
  type        = string
  default     = "devops-task"
}

variable "state_bucket_name" {
  description = "Globally unique S3 bucket name for storing Terraform remote state."
  type        = string
}

variable "lock_table_name" {
  description = "DynamoDB table name for Terraform state locking."
  type        = string
  default     = "devops-task-tfstate-lock"
}
