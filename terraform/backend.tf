# Remote state is stored in S3 with encryption and native S3 state locking
# (Terraform >= 1.10 `use_lockfile = true`; DynamoDB `dynamodb_table` can also
# be supplied via `-backend-config` for backward compatibility).
#
# Initialize for an environment after running `terraform/bootstrap`:
#   terraform init \
#     -backend-config="bucket=<tfstate-bucket-name>" \
#     -backend-config="key=devops-task/staging/terraform.tfstate" \
#     -backend-config="region=us-east-1" \
#     -backend-config="dynamodb_table=<tfstate-lock-table>"

terraform {
  backend "s3" {
    encrypt      = true
    use_lockfile = true
  }
}
