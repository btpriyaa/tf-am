# main.tf (environment wiring - dev)
#
# This file only WIRES the reusable module with environment-specific
# values. All access-provisioning logic lives in modules/redshift-access.

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      ManagedBy   = "terraform-redshift-access"
      Environment = "prod"
    }
  }
}

module "redshift_access" {
  source = "../../modules/redshift-access"

  expected_aws_account_id = var.expected_aws_account_id
  expected_aws_region     = var.aws_region
  environment              = "prod"

  redshift_target_type = var.redshift_target_type
  cluster_identifier    = var.cluster_identifier
  workgroup_name         = var.workgroup_name
  database_name           = var.database_name

  data_api_auth_mode  = var.data_api_auth_mode
  data_api_secret_arn = var.data_api_secret_arn
  data_api_db_user    = var.data_api_db_user

  manage_role                = true
  manage_grants               = true
  create_user                 = false # opt in per-environment only when genuinely needed
  deprovision_mode             = "revoke_access"
  allow_user_drop               = false
  allow_public_revoke            = false
  enable_assumerole_grants        = false

  roles      = var.roles
  principals = var.principals
}
