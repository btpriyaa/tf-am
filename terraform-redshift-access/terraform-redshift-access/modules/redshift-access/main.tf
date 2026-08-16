# main.tf
#
# ACCESS-ONLY module. This file must never contain:
#   resource "aws_redshift_cluster" ...
#   resource "aws_redshift_serverless_workgroup" ...
#   resource "aws_redshift_serverless_namespace" ...
# or any resource that creates/modifies/destroys cluster, workgroup,
# networking, security group, parameter group, or IAM-role-on-cluster
# configuration. Existing infrastructure is referenced via data sources
# only, and this module's state must never take ownership of it.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# GUARDRAIL: fail-safe deployment target confirmation (section 16)
# This is a plan-time check, not a destructive operation.
# ---------------------------------------------------------------------------
resource "terraform_data" "environment_guardrail" {
  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_aws_account_id
      error_message = "Refusing to proceed: current AWS account (${data.aws_caller_identity.current.account_id}) does not match expected_aws_account_id (${var.expected_aws_account_id}). This guardrail exists to prevent a dev/test execution context from touching prod access."
    }
    precondition {
      condition     = data.aws_region.current.name == var.expected_aws_region
      error_message = "Refusing to proceed: current AWS region (${data.aws_region.current.name}) does not match expected_aws_region (${var.expected_aws_region})."
    }
    precondition {
      condition     = length(local.validation_errors) == 0
      error_message = "Refusing to proceed due to configuration validation errors:\n${join("\n", local.validation_errors)}"
    }
    precondition {
      condition     = var.redshift_target_type != "provisioned" || var.cluster_identifier != null
      error_message = "cluster_identifier is required when redshift_target_type = provisioned."
    }
    precondition {
      condition     = var.redshift_target_type != "serverless" || var.workgroup_name != null
      error_message = "workgroup_name is required when redshift_target_type = serverless."
    }
    precondition {
      condition     = length(local.sql_contains_forbidden) == 0
      error_message = "Refusing to proceed: generated SQL contains a forbidden statement (DROP/TRUNCATE/ALTER on existing objects). This should be unreachable given the module's templates - treat this as a bug, not something to override. Offending statements:\n${join("\n---\n", local.sql_contains_forbidden)}"
    }
    precondition {
      condition     = length(local.sql_contains_public_revoke) == 0
      error_message = "Refusing to proceed: generated SQL would REVOKE ... FROM PUBLIC without allow_public_revoke = true. This can change the cluster's existing security posture."
    }
  }
}

# ---------------------------------------------------------------------------
# DISCOVERY: read-only references to the EXISTING target.
# These are data sources. They cannot create, modify, or delete anything.
# ---------------------------------------------------------------------------

data "aws_redshift_cluster" "existing" {
  count               = var.redshift_target_type == "provisioned" ? 1 : 0
  cluster_identifier  = var.cluster_identifier
}

data "aws_redshiftserverless_workgroup" "existing" {
  count           = var.redshift_target_type == "serverless" ? 1 : 0
  workgroup_name  = var.workgroup_name
}

# ---------------------------------------------------------------------------
# DISCOVERY: read-only preflight query against Redshift system catalogs.
# Used to avoid blindly issuing CREATE ROLE / CREATE USER against objects
# that already exist (idempotency, section 7). The actual parsing of this
# result happens in scripts/preflight.sh as part of CI, ahead of plan/apply;
# this resource captures the same read-only discovery for use inside
# Terraform's own run so a human reviewing the plan can see current state.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "discover_roles" {
  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null
  sql                 = "SELECT role_name FROM svv_roles;"

  depends_on = [terraform_data.environment_guardrail]

  lifecycle {
    # Discovery must never be treated as a trigger for destructive action.
    # This resource only ever re-runs the SELECT; it has no side effects.
    ignore_changes = [sql]
  }
}

resource "aws_redshiftdata_statement" "discover_users" {
  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null
  sql                 = "SELECT usename FROM pg_user;"

  depends_on = [terraform_data.environment_guardrail]

  lifecycle {
    ignore_changes = [sql]
  }
}

# ---------------------------------------------------------------------------
# CHANGE SET: CREATE ROLE for module-owned roles only.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "create_role" {
  for_each = local.roles_to_create

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  sql = templatefile("${path.module}/sql/create_role.sql.tftpl", {
    role_name = each.key
  })

  depends_on = [
    terraform_data.environment_guardrail,
    aws_redshiftdata_statement.discover_roles,
  ]

  lifecycle {
    precondition {
      condition     = can(regex(local.identifier_pattern, each.key))
      error_message = "Role name '${each.key}' failed identifier validation."
    }
    # NOTE (documented limitation, section 7):
    # aws_redshiftdata_statement executes a statement on apply; it does not
    # give Terraform native drift detection for whether the role already
    # exists on subsequent runs. True idempotency for CREATE ROLE relies on
    # CI's read-only preflight (scripts/preflight.sh) skipping roles already
    # present in svv_roles, and on this SQL statement being safe to run
    # against an already-existing role only if your Redshift version treats
    # CREATE ROLE IF NOT EXISTS as supported -- verify against current AWS
    # documentation for your engine version before relying on this alone.
  }
}

# ---------------------------------------------------------------------------
# CHANGE SET: CREATE USER, disabled unless explicitly requested.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "create_user" {
  for_each = local.new_native_users

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  # PASSWORD DISABLE is used deliberately: native password-based
  # authentication is discouraged by this module's design in favor of IAM
  # authentication. If a password-based native user is genuinely required,
  # extend this to pull a Secrets Manager-resolved value at apply time
  # rather than adding a plaintext variable -- do not simply add a
  # sensitive-marked variable and assume that alone protects it (see
  # README "Secrets" section on the limits of sensitive = true).
  sql = templatefile("${path.module}/sql/create_user.sql.tftpl", {
    username          = each.key
    password_disabled = each.value.authentication == "iam"
  })

  depends_on = [
    terraform_data.environment_guardrail,
    aws_redshiftdata_statement.discover_users,
  ]

  lifecycle {
    precondition {
      condition     = var.create_user
      error_message = "create_user is false; refusing to create native user '${each.key}'."
    }
    precondition {
      condition     = can(regex(local.identifier_pattern, each.key))
      error_message = "User name '${each.key}' failed identifier validation."
    }
  }
}

# ---------------------------------------------------------------------------
# CHANGE SET: GRANT ROLE (role membership) to each principal.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "grant_role" {
  for_each = {
    for m in local.role_memberships :
    "${m.principal_name}::${m.role_name}" => m
  }

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  sql = templatefile("${path.module}/sql/grant_role.sql.tftpl", {
    role_name = each.value.role_name
    username  = each.value.principal_name
  })

  depends_on = [
    aws_redshiftdata_statement.create_role,
    aws_redshiftdata_statement.create_user,
  ]

  lifecycle {
    precondition {
      condition     = can(regex(local.identifier_pattern, each.value.principal_name))
      error_message = "Principal name '${each.value.principal_name}' failed identifier validation."
    }
  }
}

# ---------------------------------------------------------------------------
# CHANGE SET: object-level GRANTs (schema/table/view), module-owned only.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "grants" {
  for_each = {
    for idx, g in local.grant_statements :
    "${g.role_name}::${g.schema}::${g.object}" => g
    if length(g.privileges) > 0
  }

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  sql = templatefile("${path.module}/sql/grants.sql.tftpl", {
    object_type = each.value.object
    schema_name = each.value.schema
    role_name   = each.value.role_name
    privileges  = each.value.privileges
  })

  depends_on = [aws_redshiftdata_statement.create_role]

  lifecycle {
    precondition {
      condition     = var.manage_grants
      error_message = "manage_grants is false; refusing to issue grant for role '${each.value.role_name}'."
    }
    precondition {
      condition     = can(regex(local.identifier_pattern, each.value.schema))
      error_message = "Schema name '${each.value.schema}' failed identifier validation."
    }
  }
}

# ---------------------------------------------------------------------------
# OPTIONAL, INDEPENDENT: ASSUMEROLE grants for COPY/UNLOAD/Spectrum/UDFs.
# Explicitly NOT the same thing as IAM authentication to Redshift.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "assumerole_grant" {
  for_each = var.enable_assumerole_grants ? {
    for g in local.assumerole_grants : "${g.role_name}::${g.iam_role_arn}" => g
  } : {}

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  sql = templatefile("${path.module}/sql/assumerole_grant.sql.tftpl", {
    role_name    = each.value.role_name
    iam_role_arn = each.value.iam_role_arn
  })

  depends_on = [aws_redshiftdata_statement.create_role]

  lifecycle {
    precondition {
      condition     = can(regex("^arn:aws[a-zA-Z-]*:iam::[0-9]{12}:role/.+$", each.value.iam_role_arn))
      error_message = "ASSUMEROLE grant target '${each.value.iam_role_arn}' is not a valid IAM role ARN."
    }
  }
}

# ---------------------------------------------------------------------------
# SAFE OFFBOARDING: revoke module-owned role membership only, never a
# DROP USER, unless the double-gated block below is separately triggered.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "revoke_role_membership" {
  for_each = {
    for m in local.offboard_role_revocations :
    "${m.principal_name}::${m.role_name}" => m
  }

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  sql = templatefile("${path.module}/sql/revoke_role.sql.tftpl", {
    role_name = each.value.role_name
    username  = each.value.principal_name
  })
}

# ---------------------------------------------------------------------------
# DESTRUCTIVE, DOUBLE-GATED: DROP USER. Off by default at two layers.
# ---------------------------------------------------------------------------

resource "aws_redshiftdata_statement" "drop_user" {
  for_each = local.users_to_drop

  cluster_identifier = var.redshift_target_type == "provisioned" ? var.cluster_identifier : null
  workgroup_name      = var.redshift_target_type == "serverless" ? var.workgroup_name : null
  database            = var.database_name
  secret_arn          = var.data_api_auth_mode == "secrets_manager" ? var.data_api_secret_arn : null
  db_user             = var.data_api_auth_mode == "temporary_credentials" ? var.data_api_db_user : null

  sql = templatefile("${path.module}/sql/drop_user.sql.tftpl", {
    username = each.key
  })

  depends_on = [aws_redshiftdata_statement.revoke_role_membership]

  lifecycle {
    precondition {
      condition     = var.allow_user_drop
      error_message = "allow_user_drop is false; refusing to drop user '${each.key}'. Default offboarding uses deprovision_mode = revoke_access."
    }
    precondition {
      condition     = can(regex(local.identifier_pattern, each.key))
      error_message = "User name '${each.key}' failed identifier validation."
    }
  }
}
