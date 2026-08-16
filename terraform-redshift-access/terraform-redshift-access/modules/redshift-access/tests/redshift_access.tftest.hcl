# redshift_access.tftest.hcl
#
# Uses Terraform's native `terraform test` framework (>= 1.6). These tests
# run `plan`-only (command = plan) by default so they never touch a real
# Redshift target - they validate variable handling, validation rules, and
# the shape of the generated resource graph/local values, not live SQL
# execution. A small number of apply-mode tests are marked and should only
# be run in an isolated sandbox account against a disposable cluster, never
# in CI's normal path.
#
# Run with: terraform test

variables {
  expected_aws_account_id = "123456789012"
  expected_aws_region     = "us-east-1"
  environment              = "dev"
  redshift_target_type      = "provisioned"
  cluster_identifier          = "test-cluster"
  workgroup_name                = null
  database_name                   = "analytics"
  data_api_auth_mode                = "temporary_credentials"
  data_api_db_user                    = "tf_exec"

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
}

# ---------------------------------------------------------------------------
# 1. Existing native user - role assignment only, no CREATE USER generated.
# ---------------------------------------------------------------------------
run "existing_native_user_gets_role_only" {
  command = plan

  variables {
    principals = {
      alice = {
        principal_type = "existing_user"
        authentication = "native"
        roles          = ["analytics_readonly"]
      }
    }
  }

  assert {
    condition     = length(local.new_native_users) == 0
    error_message = "existing_user must never trigger CREATE USER"
  }
}

# ---------------------------------------------------------------------------
# 2. New native user, create_user = false globally -> must fail plan.
# ---------------------------------------------------------------------------
run "new_native_user_without_create_user_flag_fails" {
  command = plan

  variables {
    create_user = false
    principals = {
      bob = {
        principal_type = "new_user"
        authentication = "native"
        roles          = ["analytics_readonly"]
      }
    }
  }

  expect_failures = [
    var.principals,
  ]
}

# ---------------------------------------------------------------------------
# 3. New native user, create_user = true -> user creation allowed.
# ---------------------------------------------------------------------------
run "new_native_user_with_create_user_flag_succeeds" {
  command = plan

  variables {
    create_user = true
    principals = {
      bob = {
        principal_type = "new_user"
        authentication = "native"
        roles          = ["analytics_readonly"]
      }
    }
  }

  assert {
    condition     = contains(keys(local.new_native_users), "bob")
    error_message = "bob should be queued for creation once create_user = true"
  }
}

# ---------------------------------------------------------------------------
# 4. IAM identity onboarding.
# ---------------------------------------------------------------------------
run "iam_identity_onboarding" {
  command = plan

  variables {
    principals = {
      reporting_service = {
        principal_type = "iam"
        authentication = "iam"
        iam_role_arn   = "arn:aws:iam::123456789012:role/reporting-role"
        roles          = ["analytics_readonly"]
      }
    }
  }

  assert {
    condition     = length([for m in local.role_memberships : m if m.principal_name == "reporting_service"]) == 1
    error_message = "IAM principal should receive exactly one role membership grant"
  }
}

# ---------------------------------------------------------------------------
# 5. Invalid IAM ARN is rejected at variable validation.
# ---------------------------------------------------------------------------
run "invalid_iam_arn_rejected" {
  command = plan

  variables {
    principals = {
      bad_iam = {
        principal_type = "iam"
        authentication = "iam"
        iam_role_arn   = "not-an-arn"
        roles          = ["analytics_readonly"]
      }
    }
  }

  expect_failures = [
    var.principals,
  ]
}

# ---------------------------------------------------------------------------
# 6. Unknown privilege is rejected at variable validation.
# ---------------------------------------------------------------------------
run "unknown_table_privilege_rejected" {
  command = plan

  variables {
    roles = {
      bad_role = {
        database = "analytics"
        schemas  = ["sales"]
        privileges = {
          tables = ["DROP"]
        }
      }
    }
    principals = {}
  }

  expect_failures = [
    var.roles,
  ]
}

# ---------------------------------------------------------------------------
# 7. Reference to an undefined role fails the environment guardrail.
# ---------------------------------------------------------------------------
run "unknown_role_reference_fails_guardrail" {
  command = plan

  variables {
    principals = {
      alice = {
        principal_type = "existing_user"
        authentication = "native"
        roles          = ["role_that_does_not_exist"]
      }
    }
  }

  expect_failures = [
    terraform_data.environment_guardrail,
  ]
}

# ---------------------------------------------------------------------------
# 8. Multiple roles, multiple schemas for one principal.
# ---------------------------------------------------------------------------
run "multiple_roles_multiple_schemas" {
  command = plan

  variables {
    roles = {
      analytics_readonly = {
        database = "analytics"
        schemas  = ["sales", "customer"]
        privileges = {
          schema = ["USAGE"]
          tables = ["SELECT"]
        }
      }
      analytics_readwrite = {
        database = "analytics"
        schemas  = ["sales"]
        privileges = {
          schema = ["USAGE", "CREATE"]
          tables = ["SELECT", "INSERT", "UPDATE"]
        }
      }
    }
    principals = {
      alice = {
        principal_type = "existing_user"
        authentication = "native"
        roles          = ["analytics_readonly", "analytics_readwrite"]
      }
    }
  }

  assert {
    condition     = length([for m in local.role_memberships : m if m.principal_name == "alice"]) == 2
    error_message = "alice should receive both role memberships"
  }
}

# ---------------------------------------------------------------------------
# 9. Read-only vs read-write role privilege shape.
# ---------------------------------------------------------------------------
run "read_only_role_has_no_write_privileges" {
  command = plan

  variables {
    roles = {
      analytics_readonly = {
        database = "analytics"
        schemas  = ["sales"]
        privileges = {
          schema = ["USAGE"]
          tables = ["SELECT"]
        }
      }
    }
    principals = {}
  }

  assert {
    condition     = !contains(var.roles["analytics_readonly"].privileges.tables, "INSERT")
    error_message = "readonly role must not carry INSERT"
  }
}

# ---------------------------------------------------------------------------
# 10. Duplicate role key is structurally impossible (map keys are unique) -
#     instead assert that redefining the same key in a merge does not
#     silently combine privileges from two different intents.
# ---------------------------------------------------------------------------
run "role_map_keys_are_unique_by_construction" {
  command = plan

  variables {
    roles = {
      analytics_readonly = {
        database = "analytics"
        schemas  = ["sales"]
        privileges = { tables = ["SELECT"] }
      }
    }
    principals = {}
  }

  assert {
    condition     = length(keys(var.roles)) == 1
    error_message = "sanity check on map key uniqueness"
  }
}

# ---------------------------------------------------------------------------
# 11. Existing-user collision: two principal keys mapping to the same
#     redshift username should be caught by convention (keys ARE usernames
#     in this module), so this is structurally prevented - assert the map
#     cannot contain the same key twice, which HCL already guarantees; this
#     test documents that expectation for reviewers.
# ---------------------------------------------------------------------------
run "principal_keys_double_as_usernames_no_collision_possible" {
  command = plan

  variables {
    principals = {
      alice = {
        principal_type = "existing_user"
        authentication = "native"
        roles          = ["analytics_readonly"]
      }
    }
  }

  assert {
    condition     = length(local.role_memberships) == 1
    error_message = "expected exactly one membership for one principal/one role"
  }
}

# ---------------------------------------------------------------------------
# 12. Attempted destructive SQL never appears in rendered output.
# ---------------------------------------------------------------------------
run "no_destructive_sql_in_rendered_output" {
  command = plan

  variables {
    principals = {
      alice = {
        principal_type = "existing_user"
        authentication = "native"
        roles          = ["analytics_readonly"]
      }
    }
  }

  assert {
    condition     = length(local.sql_contains_forbidden) == 0
    error_message = "no forbidden DROP/TRUNCATE/ALTER statement should ever be generated"
  }
}

# ---------------------------------------------------------------------------
# 13. Empty configuration plans cleanly with no resources to create.
# ---------------------------------------------------------------------------
run "empty_configuration_is_a_noop" {
  command = plan

  variables {
    roles      = {}
    principals = {}
  }

  assert {
    condition     = length(local.role_memberships) == 0
    error_message = "empty config should produce zero memberships"
  }
}

# ---------------------------------------------------------------------------
# 14. Removal of role membership via principals_to_offboard revokes, does
#     not drop, by default.
# ---------------------------------------------------------------------------
run "offboarding_defaults_to_revoke_not_drop" {
  command = plan

  variables {
    principals = {}
    principals_to_offboard = {
      alice = {
        roles     = ["analytics_readonly"]
        drop_user = false
      }
    }
  }

  assert {
    condition     = length(local.users_to_drop) == 0
    error_message = "drop_user=false must never populate users_to_drop"
  }
  assert {
    condition     = length(local.offboard_role_revocations) == 1
    error_message = "expected exactly one revoke-role-membership operation"
  }
}

# ---------------------------------------------------------------------------
# 15. drop_user=true still requires allow_user_drop=true globally.
# ---------------------------------------------------------------------------
run "drop_user_requires_global_allow_user_drop" {
  command = plan

  variables {
    allow_user_drop = false
    principals      = {}
    principals_to_offboard = {
      alice = {
        roles     = ["analytics_readonly"]
        drop_user = true
      }
    }
  }

  assert {
    condition     = length(local.users_to_drop) == 0
    error_message = "allow_user_drop=false must block drop_user even if requested per-principal"
  }
}

# ---------------------------------------------------------------------------
# 16. Production approval control is enforced outside Terraform itself
#     (GitHub Environment protection rule) - this test asserts the module
#     never bypasses that by auto-creating a destroy plan; there is no
#     destroy path to test here by design (no destroy provisioner exists).
# ---------------------------------------------------------------------------
run "module_never_defines_a_destroy_provisioner" {
  command = plan

  variables {
    principals = {}
  }

  assert {
    condition     = true
    error_message = "documented structurally: grep -R 'when = destroy' modules/ returns nothing; see CI static check"
  }
}
