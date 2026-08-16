# =============================================================================
# variables.tf
# All inputs are validated defensively. Anything not on an allowlist is
# rejected at plan time rather than reaching generated SQL.
# =============================================================================

variable "expected_aws_account_id" {
  description = "AWS account ID this configuration is allowed to run against. Apply fails if the caller identity does not match."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.expected_aws_account_id))
    error_message = "expected_aws_account_id must be a 12-digit AWS account ID."
  }
}

variable "expected_aws_region" {
  description = "AWS region this configuration is allowed to run against."
  type        = string
}

variable "environment" {
  description = "Logical environment name. Used to prevent cross-environment apply and for audit output."
  type        = string
  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment must be one of: dev, test, prod."
  }
}

variable "redshift_target_type" {
  description = "Whether the existing Redshift target is a provisioned cluster or Redshift Serverless."
  type        = string
  validation {
    condition     = contains(["provisioned", "serverless"], var.redshift_target_type)
    error_message = "redshift_target_type must be either \"provisioned\" or \"serverless\"."
  }
}

variable "cluster_identifier" {
  description = "Identifier of the EXISTING provisioned Redshift cluster. Required when redshift_target_type = \"provisioned\". Referenced via data source only; never managed."
  type        = string
  default     = null
}

variable "workgroup_name" {
  description = "Name of the EXISTING Redshift Serverless workgroup. Required when redshift_target_type = \"serverless\"."
  type        = string
  default     = null
}

variable "database_name" {
  description = "Name of the EXISTING database inside the cluster/workgroup that access will be provisioned against."
  type        = string
  validation {
    condition     = can(regex("^[a-zA-Z_][a-zA-Z0-9_]{0,127}$", var.database_name))
    error_message = "database_name must be a valid unquoted Redshift identifier."
  }
}

variable "data_api_auth_mode" {
  description = "How the Redshift Data API authenticates the Terraform/CI execution identity: \"temporary_credentials\" (GetClusterCredentials/GetClusterCredentialsWithIAM via the calling IAM role, no secret) or \"secrets_manager\" (an EXISTING secret ARN)."
  type        = string
  default     = "temporary_credentials"
  validation {
    condition     = contains(["temporary_credentials", "secrets_manager"], var.data_api_auth_mode)
    error_message = "data_api_auth_mode must be \"temporary_credentials\" or \"secrets_manager\"."
  }
}

variable "data_api_secret_arn" {
  description = "ARN of an EXISTING Secrets Manager secret used by the Redshift Data API to authenticate the Terraform execution DB user. This module never creates or writes this secret."
  type        = string
  default     = null
  sensitive   = true
  validation {
    condition     = var.data_api_secret_arn == null || can(regex("^arn:aws[a-zA-Z-]*:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:.+$", var.data_api_secret_arn))
    error_message = "data_api_secret_arn must be a valid Secrets Manager ARN."
  }
}

variable "data_api_db_user" {
  description = "Database user the Redshift Data API executes SQL as, when data_api_auth_mode = \"temporary_credentials\". Must be an existing, least-privilege Terraform execution user (see README)."
  type        = string
  default     = null
}

variable "manage_role" {
  description = "Whether this module is allowed to CREATE Redshift roles that appear in var.roles. Existing roles are always only referenced, never altered structurally."
  type        = bool
  default     = true
}

variable "manage_grants" {
  description = "Whether this module is allowed to issue GRANT/REVOKE statements for object privileges defined in var.roles."
  type        = bool
  default     = true
}

variable "create_user" {
  description = "Global switch for whether NEW native Redshift users may be created. Existing users are never recreated regardless of this flag. Default false."
  type        = bool
  default     = false
}

variable "deprovision_mode" {
  description = "Default offboarding behavior. \"revoke_access\" only revokes module-owned role membership. \"drop_user\" is only ever honored per-principal in var.principals_to_offboard, and only when allow_user_drop = true."
  type        = string
  default     = "revoke_access"
  validation {
    condition     = contains(["revoke_access", "drop_user"], var.deprovision_mode)
    error_message = "deprovision_mode must be \"revoke_access\" or \"drop_user\"."
  }
}

variable "allow_user_drop" {
  description = "Master safety interlock. Must be explicitly true before DROP USER is ever generated for anyone, even if listed in principals_to_offboard. Default false."
  type        = bool
  default     = false
}

variable "allow_public_revoke" {
  description = "Hard safety interlock for REVOKE ... FROM PUBLIC statements, which can change the cluster's existing security posture. Default false."
  type        = bool
  default     = false
}

variable "manage_default_privileges" {
  description = "Whether ALTER DEFAULT PRIVILEGES statements may be generated for module-owned roles/schemas. Default false."
  type        = bool
  default     = false
}

variable "enable_assumerole_grants" {
  description = "Enables the OPTIONAL, INDEPENDENT Redshift ASSUMEROLE authorization capability used for COPY/UNLOAD/Spectrum/external functions. This is unrelated to IAM authentication used to connect to Redshift. Default false."
  type        = bool
  default     = false
}

variable "enable_federation" {
  description = "Enables optional mapping of Redshift roles/users to an external identity provider via IAM Identity Center. Disabled by default; exact IdP-side wiring is out of this module's scope."
  type        = bool
  default     = false
}

variable "allowed_database_privileges" {
  description = "Allowlisted database-level privileges."
  type        = list(string)
  default     = ["CONNECT", "TEMP"]
  validation {
    condition     = alltrue([for p in var.allowed_database_privileges : contains(["CONNECT", "TEMP", "CREATE"], p)])
    error_message = "allowed_database_privileges may only contain CONNECT, TEMP, CREATE."
  }
}

variable "allowed_schema_privileges" {
  description = "Allowlisted schema-level privileges."
  type        = list(string)
  default     = ["USAGE", "CREATE"]
  validation {
    condition     = alltrue([for p in var.allowed_schema_privileges : contains(["USAGE", "CREATE"], p)])
    error_message = "allowed_schema_privileges may only contain USAGE, CREATE."
  }
}

variable "allowed_table_privileges" {
  description = "Allowlisted table/view-level privileges. SUPERUSER and ALL are never permitted here."
  type        = list(string)
  default     = ["SELECT", "INSERT", "UPDATE", "DELETE"]
  validation {
    condition     = alltrue([for p in var.allowed_table_privileges : contains(["SELECT", "INSERT", "UPDATE", "DELETE", "REFERENCES"], p)])
    error_message = "allowed_table_privileges may only contain SELECT, INSERT, UPDATE, DELETE, REFERENCES."
  }
}

variable "roles" {
  description = "Map of Redshift RBAC roles this module owns, keyed by role name. Each role maps to a database/schema scope and a privilege set drawn strictly from the allowlisted privileges above."
  type = map(object({
    database = string
    schemas  = list(string)
    privileges = object({
      database = optional(list(string), [])
      schema   = optional(list(string), [])
      tables   = optional(list(string), [])
      views    = optional(list(string), [])
    })
  }))
  default = {}

  validation {
    condition     = alltrue([for k, r in var.roles : can(regex("^[a-z_][a-z0-9_]{0,62}$", k))])
    error_message = "Role keys/names must be lowercase, start with a letter or underscore, and be <= 63 chars."
  }
  validation {
    condition     = alltrue(flatten([for k, r in var.roles : [for p in r.privileges.database : contains(["CONNECT", "TEMP", "CREATE"], p)]]))
    error_message = "roles[*].privileges.database contains a privilege outside the allowlist."
  }
  validation {
    condition     = alltrue(flatten([for k, r in var.roles : [for p in r.privileges.schema : contains(["USAGE", "CREATE"], p)]]))
    error_message = "roles[*].privileges.schema contains a privilege outside the allowlist."
  }
  validation {
    condition     = alltrue(flatten([for k, r in var.roles : [for p in r.privileges.tables : contains(["SELECT", "INSERT", "UPDATE", "DELETE", "REFERENCES"], p)]]))
    error_message = "roles[*].privileges.tables contains a privilege outside the allowlist (no SUPERUSER/ALL)."
  }
  validation {
    condition     = alltrue(flatten([for k, r in var.roles : [for p in r.privileges.views : contains(["SELECT"], p)]]))
    error_message = "roles[*].privileges.views may only contain SELECT."
  }
}

variable "principals" {
  description = "Map of identities to onboard, keyed by a stable logical key. IAM authentication to Redshift is NOT the same as Redshift ASSUMEROLE for COPY/UNLOAD/Spectrum - the latter is wired via enable_assumerole_grants."
  type = map(object({
    principal_type   = string # "existing_user" | "new_user" | "iam"
    authentication   = string # "native" | "iam"
    iam_role_arn     = optional(string)
    create_user      = optional(bool, false)
    secret_arn       = optional(string)
    roles            = list(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for k, p in var.principals : contains(["existing_user", "new_user", "iam"], p.principal_type)])
    error_message = "principals[*].principal_type must be existing_user, new_user, or iam."
  }
  validation {
    condition     = alltrue([for k, p in var.principals : contains(["native", "iam"], p.authentication)])
    error_message = "principals[*].authentication must be native or iam."
  }
  validation {
    condition = alltrue([
      for k, p in var.principals :
      p.principal_type != "iam" || (p.iam_role_arn != null && can(regex("^arn:aws[a-zA-Z-]*:iam::[0-9]{12}:role/.+$", p.iam_role_arn)))
    ])
    error_message = "principals[*] with principal_type = \"iam\" must supply a valid iam_role_arn."
  }
  validation {
    condition = alltrue([
      for k, p in var.principals :
      p.principal_type != "new_user" || var.create_user || p.create_user
    ])
    error_message = "principal_type = \"new_user\" requires create_user = true globally or on that principal; user creation is opt-in (section 3/4)."
  }
  validation {
    condition     = alltrue([for k, p in var.principals : can(regex("^[a-zA-Z_][a-zA-Z0-9_]{0,127}$", k))])
    error_message = "Principal keys must be valid Redshift identifiers (they double as the Redshift username unless documented otherwise in the README)."
  }
}

variable "principals_to_offboard" {
  description = <<-EOT
    Explicit, separate list of principals being administratively removed.
    This is NOT inferred automatically from principals going missing from
    var.principals - offboarding must be an explicit, reviewable action.
    Default behavior per entry is role-membership revocation only. Setting
    drop_user = true on an entry additionally requires allow_user_drop =
    true at the module level before DROP USER is generated (double gate,
    section 5).
  EOT
  type = map(object({
    roles      = list(string) # roles to revoke membership from
    drop_user  = optional(bool, false)
  }))
  default = {}
}

variable "tags" {
  description = "Tags applied to any taggable AWS resources this module creates (e.g. an optional Secrets Manager secret for a new native user)."
  type        = map(string)
  default     = {}
}
