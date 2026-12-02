variable "aws_region" {
  description = "AWS region where resources are provisioned."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project identifier used for naming and tagging resources."
  type        = string
  default     = "devops-task"
}

variable "environment" {
  description = "Deployment environment (staging or production)."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be either \"staging\" or \"production\"."
  }
}

variable "instance_type" {
  description = "EC2 instance type (t3.micro is AWS Free Tier eligible)."
  type        = string
  default     = "t3.micro"
}

variable "app_port" {
  description = "Host port exposed by the security group and mapped to container port 8080."
  type        = number
  default     = 8080

  validation {
    condition     = var.app_port >= 1 && var.app_port <= 65535
    error_message = "app_port must be between 1 and 65535."
  }
}

variable "app_version" {
  description = "Application semantic version passed to the container."
  type        = string
  default     = "1.0.0"
}

variable "log_level" {
  description = "Application log level (debug, info, warn, error)."
  type        = string
  default     = "info"

  validation {
    condition     = contains(["debug", "info", "warn", "error"], var.log_level)
    error_message = "log_level must be one of: debug, info, warn, error."
  }
}

variable "container_image" {
  description = "Container image URI to bootstrap on the EC2 instance (GHCR or ECR)."
  type        = string
  default     = "ghcr.io/shamimreza/careguideassignment:1.0.0"
}

variable "allowed_ingress_cidrs" {
  description = "CIDR blocks allowed to reach app_port. Restrict to corporate/ALB CIDRs in production."
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.allowed_ingress_cidrs) > 0
    error_message = "allowed_ingress_cidrs must contain at least one CIDR block."
  }
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period in days."
  type        = number
  default     = 14

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "log_retention_days must be a valid CloudWatch Logs retention value."
  }
}

variable "enable_detailed_monitoring" {
  description = "Enable 1-minute EC2 CloudWatch detailed monitoring."
  type        = bool
  default     = false
}

variable "root_volume_size_gb" {
  description = "Encrypted gp3 root EBS volume size in GiB."
  type        = number
  default     = 20

  validation {
    condition     = var.root_volume_size_gb >= 8 && var.root_volume_size_gb <= 100
    error_message = "root_volume_size_gb must be between 8 and 100 GiB."
  }
}

variable "github_repository" {
  description = "Optional GitHub repository (<owner>/<repo>) to configure OIDC deploy role for GitHub Actions."
  type        = string
  default     = ""
}
