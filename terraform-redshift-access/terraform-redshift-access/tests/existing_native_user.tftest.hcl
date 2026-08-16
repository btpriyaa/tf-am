# existing_native_user.tftest.hcl
# Asserts that referencing an existing native user never plans a
# create_user statement, matching the "existing users are referenced,
# never recreated" ownership rule.

variables {
  redshift_target_type    = "provisioned"
  cluster_identifier      = "dev-analytics-cluster"
  database_name           = "analytics"
  environment              = "dev"
  expected_aws_account_id  = "123456789012"
  expected_aws_region      = "us-east-1"
  create_user              = false

  roles = {
    analytics_readonly = {
      database = "analytics"
      schemas  = ["sales"]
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
}

run "no_create_user_statement_for_existing_user" {
  command = plan

  assert {
    condition     = length([for k, v in aws_redshiftdata_statement.create_user : k]) == 0
    error_message = "create_user statement must not be planned for an existing_user principal."
  }
}
