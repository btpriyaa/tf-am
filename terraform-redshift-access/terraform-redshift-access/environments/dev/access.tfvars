# access.tfvars (dev)
# No secrets belong in this file. Passwords are never set here - see README.

aws_region               = "us-east-1"
expected_aws_account_id  = "111111111111"

redshift_target_type = "provisioned"
cluster_identifier    = "analytics-dev-cluster"
workgroup_name          = null
database_name             = "analytics"

data_api_auth_mode = "temporary_credentials"
data_api_db_user    = "tf_redshift_access_exec"

roles = {
  analytics_readonly = {
    database = "analytics"
    schemas  = ["sales", "customer"]
    privileges = {
      schema = ["USAGE"]
      tables = ["SELECT"]
      views  = ["SELECT"]
    }
  }

  analytics_readwrite = {
    database = "analytics"
    schemas  = ["sales"]
    privileges = {
      schema = ["USAGE", "CREATE"]
      tables = ["SELECT", "INSERT", "UPDATE"]
      views  = ["SELECT"]
    }
  }
}

principals = {
  # Existing native Redshift user - Terraform assigns a role only, never
  # recreates or alters the user itself.
  alice = {
    principal_type = "existing_user"
    authentication = "native"
    roles          = ["analytics_readonly"]
  }

  # IAM-authenticated service identity.
  reporting_service = {
    principal_type = "iam"
    authentication = "iam"
    iam_role_arn   = "arn:aws:iam::111111111111:role/reporting-role"
    roles          = ["analytics_readonly"]
  }
}
