# =============================================================================
# locals.tf
# Normalizes desired state and renders SQL from templates. No SQL string
# concatenation of raw user input happens outside identifier-validated
# locals - see validation_errors below and the per-resource preconditions
# in main.tf, which are defense-in-depth on top of variables.tf validation
# blocks.
# =============================================================================

locals {
  identifier_pattern = "^[a-zA-Z_][a-zA-Z0-9_]{0,127}$"

  # ---------------------------------------------------------------------
  # Aggregated defense-in-depth validation. variables.tf validation blocks
  # already reject most of this at plan time; this local exists so the
  # environment_guardrail precondition in main.tf has one place to check,
  # and so this list is easy to extend as the module grows.
  # ---------------------------------------------------------------------
  invalid_role_names = [
    for k, r in var.roles : k if !can(regex(local.identifier_pattern, k))
  ]

  invalid_schema_names = distinct(flatten([
    for k, r in var.roles : [
      for s in r.schemas : s if !can(regex(local.identifier_pattern, s))
    ]
  ]))

  invalid_principal_names = [
    for k, p in var.principals : k if !can(regex(local.identifier_pattern, k))
  ]

  roles_referenced_by_principals = distinct(flatten([
    for k, p in var.principals : p.roles
  ]))

  undefined_roles_referenced = [
    for r in local.roles_referenced_by_principals : r if !contains(keys(var.roles), r)
  ]

  validation_errors = concat(
    [for n in local.invalid_role_names : "Invalid role name: ${n}"],
    [for n in local.invalid_schema_names : "Invalid schema name: ${n}"],
    [for n in local.invalid_principal_names : "Invalid principal/username: ${n}"],
    [for n in local.undefined_roles_referenced : "Principal references undefined role: ${n}"],
  )

  # ---------------------------------------------------------------------
  # CHANGE SET inputs
  # ---------------------------------------------------------------------

  # NOTE (documented limitation - section 7): true "already exists, skip"
  # idempotency is enforced by scripts/preflight.sh in CI *before* this
  # plan is generated, by pruning roles_to_create.json / users to what
  # genuinely needs creating and feeding that back as tfvars. Within a
  # single Terraform evaluation there is no native data source that reads
  # back Redshift Data API query results synchronously, so this local by
  # itself does not do live drift detection - see README "Drift detection".
  roles_to_create = var.manage_role ? var.roles : {}

  new_native_users = {
    for k, p in var.principals : k => p
    if p.principal_type == "new_user" && (var.create_user || p.create_user)
  }

  role_memberships = flatten([
    for k, p in var.principals : [
      for r in p.roles : {
        principal_name = k
        role_name      = r
      }
    ]
  ])

  # One entry per (role, schema, object-class), object-class in {SCHEMA, TABLE, VIEW}.
  grant_statements = flatten([
    for role_name, r in var.roles : flatten([
      for schema in r.schemas : [
        {
          role_name  = role_name
          schema     = schema
          object     = "SCHEMA"
          privileges = r.privileges.schema
        },
        {
          role_name  = role_name
          schema     = schema
          object     = "TABLE"
          privileges = r.privileges.tables
        },
        {
          role_name  = role_name
          schema     = schema
          object     = "VIEW"
          privileges = r.privileges.views
        },
      ]
    ])
  ])

  # ASSUMEROLE (optional, independent of Redshift authentication - section
  # 1/8). Only ever wired for principal_type = "iam" entries that carry an
  # iam_role_arn, and only rendered at all when enable_assumerole_grants =
  # true (checked in main.tf's for_each, not here, so this local stays
  # pure/inspectable regardless of the flag).
  assumerole_grants = distinct(flatten([
    for k, p in var.principals : [
      for r in p.roles : {
        role_name    = r
        iam_role_arn = p.iam_role_arn
      }
      if p.principal_type == "iam" && p.iam_role_arn != null
    ]
  ]))

  # Offboarding: revoke role membership for every (principal, role) pair
  # listed in principals_to_offboard. DROP USER is a strictly separate,
  # double-gated set below.
  offboard_role_revocations = flatten([
    for k, p in var.principals_to_offboard : [
      for r in p.roles : {
        principal_name = k
        role_name      = r
      }
    ]
  ])

  users_to_drop = var.allow_user_drop ? {
    for k, p in var.principals_to_offboard : k => p
    if p.drop_user
  } : {}

  # ---------------------------------------------------------------------
  # Forbidden-statement guard (section 9). Redundant, local copy of the
  # check scripts/validate-access.sh runs in CI - belt-and-suspenders so a
  # local `terraform apply` outside CI is also protected. This inspects
  # the templates as they will actually be rendered.
  # ---------------------------------------------------------------------
  forbidden_patterns = [
    "DROP DATABASE", "DROP SCHEMA", "DROP TABLE", "DROP VIEW",
    "TRUNCATE", "ALTER DATABASE", "ALTER TABLE", "ALTER CLUSTER",
  ]

  rendered_role_create_sql = {
    for name, r in local.roles_to_create : name => templatefile("${path.module}/sql/create_role.sql.tftpl", {
      role_name = name
    })
  }

  rendered_user_create_sql = {
    for k, p in local.new_native_users : k => templatefile("${path.module}/sql/create_user.sql.tftpl", {
      username           = k
      password_disabled  = p.authentication == "iam"
    })
  }

  rendered_grant_sql = var.manage_grants ? {
    for idx, g in local.grant_statements :
    "${g.role_name}::${g.schema}::${g.object}" => templatefile("${path.module}/sql/grants.sql.tftpl", {
      object_type = g.object
      schema_name = g.schema
      role_name   = g.role_name
      privileges  = g.privileges
    })
    if length(g.privileges) > 0
  } : {}

  all_generated_sql = concat(
    values(local.rendered_role_create_sql),
    values(local.rendered_user_create_sql),
    values(local.rendered_grant_sql),
  )

  sql_contains_forbidden = [
    for stmt in local.all_generated_sql : stmt
    if length([for pat in local.forbidden_patterns : pat if strcontains(upper(stmt), pat)]) > 0
  ]

  sql_contains_unsanctioned_drop_user = [
    for stmt in local.all_generated_sql : stmt if strcontains(upper(stmt), "DROP USER")
  ]

  sql_contains_public_revoke = [
    for stmt in local.all_generated_sql : stmt
    if !var.allow_public_revoke && strcontains(upper(stmt), "REVOKE") && strcontains(upper(stmt), "PUBLIC")
  ]
}
