# terraform-redshift-access

Terraform module and CI/CD pipeline for provisioning **access only** to an
**existing** Amazon Redshift environment. This repository never creates,
modifies, resizes, or destroys the Redshift cluster, Serverless workgroup,
networking, security groups, parameter groups, encryption configuration, or
any other cluster-level infrastructure. It owns a narrow, explicit slice of
the environment: Redshift RBAC roles, role membership, and object-level
grants for principals you explicitly configure.

## Assumptions this build made (read first)

The spec left some implementation choices open. These were resolved as
follows, for safety, and are easy to revisit:

- **CI/CD platform**: GitHub Actions with OIDC (no long-lived AWS keys).
  The stage sequence is platform-agnostic; porting to GitLab CI or
  CodePipeline means re-expressing the same jobs, not redesigning them.
- **State backend**: S3 + DynamoDB lock table, wired via `backend.hcl` per
  environment. This repository does not create that bucket/table - they
  must be provisioned in infrastructure this module doesn't own.
- **SQL execution layer**: `aws_redshiftdata_statement` (Redshift Data
  API) via the `hashicorp/aws` provider. This is the only Terraform-native
  mechanism for issuing DDL/DML-style statements without granting network
  access to the cluster from CI. **Verify current behavior against the AWS
  provider's changelog for the exact version you pin** - Data API resource
  support has evolved across provider releases.
- **True Terraform-native drift detection for grants does not exist.**
  `aws_redshiftdata_statement` executes a statement on apply; it has no
  read-back/diff mechanism against live Redshift catalogs. Idempotency is
  achieved through `scripts/preflight.sh` (pre-plan discovery) and
  `scripts/verify-access.sh` (post-apply verification), not through
  Terraform's own state comparison. This is a real limitation - Terraform
  will not tell you a grant "changed" if someone hand-edited it outside
  this pipeline. `verify-access.sh` in the merge pipeline is the safety
  net for that class of drift.
- **Federation / IAM Identity Center**: implemented as a disabled-by-default
  scaffold (`enable_federation`). The exact IdP-to-Redshift-group mapping
  is specific to your Identity Center setup and wasn't guessed at.
- **Native user passwords**: new native users are created with
  `PASSWORD DISABLE` by default (push everyone through IAM auth). If your
  org genuinely needs native password auth, wire it through your existing,
  approved Secrets Manager rotation solution - do not add a plaintext
  Terraform variable for it (see "Secrets" below).
- **`svv_role_grants`** is the system view used to discover existing role
  membership (`granted_to_type = 'user'`). Confirm this view name and
  shape against your cluster's engine version before relying on it in
  `preflight.sh` / `verify-access.sh`.

If any of these differ from your environment, the affected files are
`modules/redshift-access/variables.tf`, `scripts/preflight.sh`, and the
environment `backend.tf` files.

---

## Architecture

```
identity (IAM role, existing native user, or new native user)
    -> Redshift RBAC role (module-owned)
        -> GRANT USAGE/CREATE on schema
        -> GRANT SELECT/INSERT/UPDATE/DELETE on tables
        -> GRANT SELECT on views
```

Permissions are attached to **roles**, not directly to users, except for
role membership itself (`GRANT ROLE x TO y`). This keeps the privilege
surface auditable and makes offboarding a single `REVOKE ROLE` instead of
hunting down per-object grants.

```
terraform-redshift-access/
├── modules/redshift-access/     # the reusable module - all logic here
│   ├── main.tf                  # data sources + aws_redshiftdata_statement resources
│   ├── variables.tf             # inputs, all validated/allowlisted
│   ├── locals.tf                # desired-state normalization + SQL rendering
│   ├── outputs.tf                # non-secret audit outputs
│   ├── versions.tf
│   ├── sql/*.sql.tftpl           # SQL templates, one concern per file
│   └── tests/*.tftest.hcl        # terraform test suite
├── environments/{dev,test,prod}/ # thin wiring + tfvars per environment, separate state
├── scripts/                      # preflight.sh, validate-access.sh, verify-access.sh
├── policies/                     # least-privilege IAM policy for the CI execution role
└── .github/workflows/            # PR plan + gated merge/apply pipeline
```

### Authentication vs. authorization

- **Authentication** = how a principal proves who it is to Redshift:
  native password (discouraged, disabled by default), or IAM (temporary
  credentials via `GetClusterCredentials`/`GetClusterCredentialsWithIAM`).
- **Authorization** = what that principal can do once connected: Redshift
  RBAC roles and the grants attached to them. This module manages
  authorization; it treats authentication as something the identity
  already has (an existing IAM role, an existing native user) or that it
  provisions narrowly (`PASSWORD DISABLE` for a new IAM-only user shell).

### ASSUMEROLE is not IAM authentication

`GRANT ASSUMEROLE ... TO ROLE x` (controlled by `enable_assumerole_grants`)
authorizes a Redshift role to use a given IAM role for `COPY`/`UNLOAD`/
Spectrum/external functions **after** the session is already connected.
It has nothing to do with how the session authenticated in the first
place. The module keeps these as separate, independently-toggleable
concerns (`principals[*].authentication` vs.
`var.enable_assumerole_grants` + `principals[*].iam_role_arn`).

---

## Module inputs (shape)

```hcl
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
  alice = {                       # existing native user - referenced, never recreated
    principal_type = "existing_user"
    authentication = "native"
    roles          = ["analytics_readonly"]
  }
  reporting_service = {            # IAM-authenticated identity
    principal_type = "iam"
    authentication = "iam"
    iam_role_arn   = "arn:aws:iam::<account>:role/reporting-role"
    roles          = ["analytics_readonly"]
  }
  new_analyst = {                  # opt-in new native user (create_user must be true)
    principal_type = "new_user"
    authentication = "iam"
    create_user    = true
    roles          = ["analytics_readonly"]
  }
}
```

Every field is validated: role/schema/username identifiers against a
Redshift-identifier regex, `iam_role_arn` against an IAM ARN pattern, and
all privilege lists against fixed allowlists (`allowed_table_privileges`
etc. in `variables.tf`) - unknown privileges fail `terraform plan`, they
don't silently pass through to SQL.

---

## Onboarding

1. Add/edit an entry in `roles` if the needed role+schema+privilege
   combination doesn't already exist.
2. Add an entry in `principals` for the identity, picking the right
   `principal_type`/`authentication` combination.
3. Open a PR against `environments/<env>/access.tfvars`. CI runs
   `fmt`/`validate`/static checks/preflight/SQL-scanning/`plan`, then posts
   the plan for peer review.
4. Merge triggers a re-plan, the SQL scanner again, a **manual production
   approval gate** (GitHub Environment protection rule), `apply`, and a
   post-apply `verify-access.sh` check.

## Offboarding

Removing someone's access is a **separate, explicit action**, not implied
by deleting their `principals` entry (a config typo shouldn't silently
revoke someone). Add them to `principals_to_offboard`:

```hcl
principals_to_offboard = {
  alice = {
    roles     = ["analytics_readonly"]
    drop_user = false   # default: revoke role membership only
  }
}
```

- Default (`drop_user = false`): generates `REVOKE ROLE ... FROM alice`
  only. The native user or IAM identity itself is untouched.
- `drop_user = true` additionally requires `allow_user_drop = true` at the
  module level (a second, global switch) before `DROP USER` is ever
  rendered. Both gates are enforced as Terraform `precondition` blocks, not
  just documentation - the plan fails closed if only one is set.

---

## Non-destructive guarantees

This module **cannot**, by construction:

- create, modify, resize, or delete the Redshift cluster/Serverless
  workgroup, its networking, security groups, subnet groups, parameter
  groups, encryption, or cluster-attached IAM roles (no such resource type
  is declared anywhere in `modules/redshift-access/*.tf` - `grep -rn
  'resource "aws_redshift' modules/` returns only the data-source-adjacent
  comments explaining why not)
- run `DROP DATABASE|SCHEMA|TABLE|VIEW`, `TRUNCATE`, or `ALTER
  DATABASE|TABLE|CLUSTER` - these strings are hard-blocked both in
  `locals.sql_contains_forbidden` (a Terraform `precondition` on
  `environment_guardrail`) and independently in CI's
  `scripts/validate-access.sh`, which scans the rendered plan JSON.
- `REVOKE ... FROM PUBLIC` unless `allow_public_revoke = true`
- `DROP USER` unless **both** `allow_user_drop = true` globally **and**
  `drop_user = true` on that specific offboarding entry
- run `terraform destroy` from CI - no job, step, or script in
  `.github/workflows/terraform-redshift-access.yml` invokes it

Existing users, roles, schemas, tables, and views are referenced via data
sources or left alone entirely; discovery (read-only `SELECT`s against
`svv_roles`/`pg_user`/`svv_role_grants`) never implies ownership. The
module only creates/grants objects explicitly listed in `roles` and
`principals`, and only when `manage_role`/`manage_grants`/`create_user`
permit it.

**State separation**: this module's Terraform state must be dedicated to
access provisioning and must never be the same state (or same backend
key) as whatever manages the cluster/workgroup itself. `backend.tf` in
each environment points at `redshift-access/<env>/terraform.tfstate` -
keep infrastructure state elsewhere.

---

## Required AWS IAM permissions (CI execution role)

See `policies/terraform-redshift-access-policy.json`. Summary:

| Need | Action(s) | Notes |
|---|---|---|
| Confirm target exists | `redshift:DescribeClusters`, `redshift-serverless:GetWorkgroup`/`ListWorkgroups` | `Resource: *` required by AWS; narrowed via region condition |
| Execute SQL | `redshift-data:ExecuteStatement`, `BatchExecuteStatement`, `DescribeStatement`, `GetStatementResult`, `ListStatements`, `CancelStatement` | `Resource: *` required by AWS for this API |
| Temp credentials (provisioned, native auth) | `redshift:GetClusterCredentials` | scoped to one `dbuser`/`dbname` ARN |
| Temp credentials (provisioned, IAM auth) | `redshift:GetClusterCredentialsWithIAM` | scoped to one `dbname` ARN |
| Temp credentials (serverless) | `redshift-serverless:GetCredentials` | scoped to one workgroup ARN |
| Secrets Manager auth | `secretsmanager:GetSecretValue` | scoped to a secret name prefix, read-only |
| KMS (if CMK-encrypted secret) | `kms:Decrypt` | scoped to one key, `kms:ViaService` condition |
| CI role assumption (optional) | `sts:AssumeRole` | only if using an OIDC-role -> deployment-role handoff |

No `redshift:ModifyCluster`, `redshift:CreateCluster`,
`redshift:DeleteCluster`, `ec2:*SecurityGroup*`, or any networking/
parameter-group action is ever granted to this role. Provision one
instance of this role **per environment**, scoped to that environment's
account/region/cluster - never share one execution role across dev/test/
prod (see "Environment isolation" below).

## Required Redshift database permissions (Terraform execution DB user)

The DB user/role the Data API authenticates as (`data_api_db_user` or the
Secrets Manager-referenced user) needs, at minimum:

- **Role-only provisioning**: ability to `GRANT`/`REVOKE` the specific
  roles this module manages - typically achieved by making the execution
  user a member of those roles with `ADMIN OPTION`, or granting it
  `sys:roleadmin` scoped to only the roles this module owns (avoid the
  broader `sys:secadmin` unless you specifically need it - `secadmin`
  additionally implies user creation/alteration and other privileges wider
  than this module needs).
- **Creating roles** (`manage_role = true`): `CREATE ROLE` capability,
  e.g. via `sys:roleadmin` or superuser-adjacent grant - Redshift ties
  `CREATE ROLE` to a small set of built-in role admin capabilities;
  consult current Redshift RBAC documentation for the least-privileged
  option on your engine version, since this has changed across Redshift
  releases.
- **Creating users** (`create_user = true` path): `CREATE USER` privilege.
- **Object grants**: ownership of, or `WITH GRANT OPTION` on, the target
  schemas/tables - the execution user cannot grant privileges it doesn't
  itself hold with grant authority.

**Do not** default this execution user to `SUPERUSER`. If you're
evaluating `sys:secadmin`, note it is broader than this module needs (it
bundles user/role administration beyond just the roles this module owns)
- prefer the narrowest built-in role or a custom role-admin grant scoped
  to exactly the role set in `var.roles`.

---

## Secrets

- No plaintext password ever appears in `.tfvars`, module source, CI
  environment files, logs, or Terraform outputs (`outputs.tf` intentionally
  contains no credential-shaped output).
- `data_api_secret_arn` is marked `sensitive = true`. **`sensitive = true`
  only suppresses console/log display - it does not prevent the value
  from being written to Terraform state.** State must be encrypted at
  rest (S3 backend with `encrypt = true`, as configured) and access-
  controlled independently of this module.
- New native users are created `PASSWORD DISABLE` by default. If your
  organization has an approved Secrets Manager-based rotation solution
  for native Redshift passwords, integrate at the point marked in
  `sql/create_user.sql.tftpl` and `locals.rendered_user_create_sql` -
  don't add a plaintext `password` variable.

---

## Drift detection - limitations

Terraform's plan/apply model assumes a resource's provider can read back
its current remote state and diff it against desired state.
`aws_redshiftdata_statement` cannot do this for the SQL side effects it
causes - Terraform only tracks "did this statement resource run", not
"is the grant still in place." Consequences:

- If someone runs `REVOKE` by hand outside this pipeline, `terraform plan`
  will show no changes even though actual access has drifted from
  configuration.
- The mitigation is `scripts/verify-access.sh`, run post-apply in the
  merge pipeline, which independently queries Redshift and fails the
  pipeline (not silently) if expected roles/memberships are missing. It
  is not equivalent to native Terraform drift detection - it verifies the
  end state at that moment, not the ongoing state.
- Consider scheduling `verify-access.sh` as a periodic, read-only CI job
  (outside the apply pipeline) if continuous drift alerting matters to
  your environment.

---

## Rollback

Because `aws_redshiftdata_statement` resources execute a statement rather
than manage a durably-diffable object, "rollback" is: revert the offending
config in Git, open a new PR, and let the pipeline generate and apply the
inverse `GRANT`/`REVOKE` statements through the normal reviewed path.
There is no `terraform state rollback` equivalent for SQL side effects -
treat every apply as forward-only and use offboarding
(`principals_to_offboard`) as the mechanism to undo a grant, not
`terraform destroy`.

---

## Environment isolation

- Separate state per environment (`environments/dev|test|prod`, separate
  backend keys).
- Separate CI execution IAM role per environment
  (`AWS_CI_ROLE_ARN` vs `AWS_CI_ROLE_ARN_PROD` in the workflow), each
  trust-scoped to only that environment's branch/workflow via OIDC
  conditions on the IAM role's trust policy (configure this on the AWS
  side; not expressible in this repo alone).
- `expected_aws_account_id` / `expected_aws_region` guardrail
  preconditions in `main.tf` fail the plan outright if the current caller
  identity or region doesn't match what that environment's `access.tfvars`
  expects - this is the mechanism that stops a dev pipeline from
  accidentally targeting prod.
- Production additionally requires a GitHub Environment protection rule
  (manual approval) before `apply` runs.

---

## CI/CD flow

**Pull request**: `terraform fmt -check` → `terraform init` →
`terraform validate` → static/security checks (`checkov`) → Redshift
read-only preflight (`preflight.sh`) → `terraform plan` → render plan as
JSON → `validate-access.sh` (blocks forbidden SQL) → publish plan to PR →
peer review required to merge.

**Merge to `main`**: re-`terraform plan` against current state (never
trusts a stale PR-time plan) → `validate-access.sh` again → **manual
production approval gate** → `terraform apply` → `verify-access.sh`
(read-only post-apply check) → audit artifacts uploaded (plan JSON +
outputs, 90-day retention).

`terraform destroy` is never invoked anywhere in the workflow.

---

## Testing

`modules/redshift-access/tests/redshift_access.tftest.hcl` uses
Terraform's native test framework (`terraform test`, requires >= 1.6) and
covers: existing native user, new native user (with/without the
`create_user` gate), IAM identity onboarding, invalid IAM ARN, unknown/
disallowed privilege, undefined role reference, multiple roles/schemas per
principal, read-only vs. read-write privilege shape, empty configuration,
offboarding defaults to revoke-not-drop, and the double gate on
`drop_user`. Run:

```
cd modules/redshift-access
terraform init
terraform test
```

All included tests run in `plan`-only mode; none of them execute SQL
against a live cluster or require real AWS credentials beyond what
`terraform validate`-level checks need.

---

## Limitations (explicit)

- No native Terraform drift detection for grants (see above) - mitigated,
  not solved, by `verify-access.sh`.
- `CREATE ROLE` idempotency relies on CI's `preflight.sh` pruning already-
  existing roles before `plan`, not on a Redshift-side `IF NOT EXISTS`
  clause (verify current Redshift SQL support for that clause on your
  engine version before assuming otherwise).
- Federation/IAM Identity Center support is a scaffold
  (`enable_federation`), not a complete IdP integration.
- The Redshift Data API's `Resource: *` requirement on `ExecuteStatement`
  et al. means IAM cannot restrict this role to "only this one cluster" at
  the action level; that boundary is enforced instead by the module's own
  `expected_aws_account_id`/`expected_aws_region`/`cluster_identifier`
  guardrail checks and by using a distinct execution role per cluster/
  environment.
