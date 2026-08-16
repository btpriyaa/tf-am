# outputs.tf
#
# No credentials, passwords, or connection secrets are ever output here.

output "provisioned_principals" {
  description = "Names of principals this module has provisioned access for."
  value       = keys(var.principals)
}

output "principal_roles" {
  description = "Map of principal name to the list of Redshift roles assigned by this module."
  value = {
    for name, p in var.principals : name => p.roles
  }
}

output "principal_authentication_modes" {
  description = "Map of principal name to authentication mode (native, iam, federated)."
  value = {
    for name, p in var.principals : name => p.authentication
  }
}

output "managed_roles" {
  description = "Names of Redshift RBAC roles this module owns and manages."
  value       = keys(var.roles)
}

output "target_database" {
  description = "Database this configuration was applied against."
  value       = var.database_name
}

output "target_schemas_by_role" {
  description = "Map of role name to the schemas it has been granted access to."
  value = {
    for role_name, role in var.roles : role_name => role.schemas
  }
}

output "redshift_target_type" {
  description = "Whether the target was a provisioned cluster or Serverless workgroup."
  value       = var.redshift_target_type
}

output "iam_authenticated_principal_arns" {
  description = "IAM role ARNs for principals using IAM authentication, for audit purposes."
  value = {
    for name, p in var.principals : name => p.iam_role_arn
    if p.principal_type == "iam"
  }
}

output "drop_user_gate_status" {
  description = "Audit-visible status of the destructive drop-user safety gate. Does not itself trigger any action."
  value = {
    allow_user_drop_global = var.allow_user_drop
    principals_flagged_for_drop = keys(local.users_to_drop)
  }
}

output "offboarded_role_memberships" {
  description = "Audit-visible list of (principal, role) pairs whose membership was revoked in this run."
  value = [
    for m in local.offboard_role_revocations : "${m.principal_name}::${m.role_name}"
  ]
}

output "assumerole_grants_enabled" {
  description = "Whether the optional, independent ASSUMEROLE authorization capability is active for this run."
  value       = var.enable_assumerole_grants
}

output "apply_environment" {
  description = "Environment and account/region this run executed against, for audit trail purposes."
  value = {
    environment = var.environment
    account_id  = data.aws_caller_identity.current.account_id
    region      = data.aws_region.current.name
  }
}
