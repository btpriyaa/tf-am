# access.tfvars (prod)
# Changes to this file require peer review AND the manual production
# approval gate defined in .github/workflows/terraform-redshift-access.yml.
aws_region               = "us-east-1"
expected_aws_account_id  = "333333333333"

redshift_target_type = "provisioned"
cluster_identifier    = "analytics-prod-cluster"
workgroup_name          = null
database_name             = "analytics"

data_api_auth_mode = "secrets_manager"
data_api_secret_arn = "arn:aws:secretsmanager:us-east-1:333333333333:secret:redshift-access-exec-prod-AbCdEf"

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

  finance_readonly = {
    database = "analytics"
    schemas  = ["finance"]
    privileges = {
      schema = ["USAGE"]
      tables = ["SELECT"]
      views  = ["SELECT"]
    }
  }
}

principals = {
  reporting_service = {
    principal_type = "iam"
    authentication = "iam"
    iam_role_arn   = "arn:aws:iam::333333333333:role/reporting-role"
    roles          = ["analytics_readonly"]
  }
}
