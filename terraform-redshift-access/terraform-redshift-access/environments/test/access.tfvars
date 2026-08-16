# access.tfvars (test) - mirror dev structurally, point at the test cluster.
aws_region               = "us-east-1"
expected_aws_account_id  = "222222222222"

redshift_target_type = "provisioned"
cluster_identifier    = "analytics-test-cluster"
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
}

principals = {
  alice = {
    principal_type = "existing_user"
    authentication = "native"
    roles          = ["analytics_readonly"]
  }
}
