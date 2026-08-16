# Terraform CI/CD for Amazon Redshift Access Provisioning

Yes. For this requirement, I would **not model it simply as “IAM-role users vs non-IAM-role users.”** Redshift has several authentication mechanisms, while the actual database authorization should ideally be handled through Redshift RBAC roles. Redshift supports temporary IAM database credentials, native database users, IAM Identity Center / federated identities, and role-based database permissions.

For your case, the safest pattern is:

**Identity → Redshift database role → schema/table permissions**

rather than:

**Identity → individual GRANT statements everywhere**

That keeps Terraform focused only on access provisioning and makes it much easier to avoid impacting the existing environment.

## Access approaches you can support

| Authentication | Typical use | Terraform treatment |
|---|---|---|
| IAM temporary credentials | AWS users/services with IAM identity | Map identity to Redshift role |
| Existing Redshift native user | Existing human/service accounts | Do **not** recreate; only assign Redshift roles |
| New native Redshift user | Legacy/app use case | Create only when explicitly requested |
| IAM Identity Center / federated IdP | Enterprise SSO | Map IdP users/groups to Redshift RBAC roles |
| Secrets Manager credential | Applications requiring DB password | Prefer secret; never put password in tfvars/state |
| `ASSUMEROLE` | COPY/UNLOAD/Spectrum AWS-resource access | Treat separately from login/access provisioning |

Redshift can disable a database user's password so that the user authenticates using temporary IAM credentials instead. It also supports external identity mapping using `EXTERNALID`.

For IAM Identity Center, Redshift can map Identity Center identities/groups to Redshift roles, which may be a better long-term model if your organization already has SSO.

---

# Code-generation prompt

You can give the following directly to a coding agent.

```text
You are a senior AWS, Amazon Redshift, Terraform, IAM, database security,
and CI/CD engineer.

Design and generate a production-grade Terraform solution for provisioning
ONLY USER ACCESS to an EXISTING Amazon Redshift environment.

IMPORTANT:
The Amazon Redshift environment already exists and contains existing
databases, schemas, tables, roles/groups, users, IAM configuration,
networking, security groups, parameter groups, Secrets Manager secrets,
and other resources.

THE TERRAFORM SOLUTION MUST NOT CREATE, MODIFY, REPLACE OR DESTROY THE
EXISTING REDSHIFT INFRASTRUCTURE.

The module must be deliberately scoped to access provisioning.

============================================================
1. OBJECTIVE
============================================================

Build a reusable Terraform module and CI/CD pipeline that manages Redshift
access for approved identities.

Primary authentication scenarios:

1. IAM-authenticated identities
   - IAM role / IAM identity
   - Temporary Redshift credentials
   - GetClusterCredentialsWithIAM or the appropriate existing authentication
     mechanism
   - Password-disabled database identities where appropriate

2. Existing native Redshift users
   - User already exists in Redshift
   - Terraform MUST NOT recreate or alter the user by default
   - Terraform assigns approved Redshift database roles only

3. Optional new native Redshift database users
   - Disabled by default
   - Only created when explicitly requested
   - Passwords must NOT appear in Terraform source code, tfvars, logs,
     Terraform outputs or Terraform state
   - If passwords are unavoidable, integrate with an existing approved
     Secrets Manager solution

4. Optional federated / IAM Identity Center identities
   - Support Redshift roles/users mapped to an external identity provider
     when applicable
   - Keep this capability optional and disabled unless configured

IMPORTANT:
Do NOT confuse IAM authentication to Redshift with Redshift ASSUMEROLE
permissions used for COPY, UNLOAD, Spectrum, external functions, etc.

Treat ASSUMEROLE as an optional independent authorization capability.

============================================================
2. AUTHORIZATION MODEL
============================================================

Use Redshift RBAC as the preferred authorization model.

Architecture:

identity
    -> Redshift role
        -> database/schema/table/view privileges

Avoid assigning permissions directly to individual users unless explicitly
required.

Example roles:

analytics_readonly
analytics_readwrite
finance_readonly
finance_readwrite
etl_executor

Allow roles to be defined per database/schema.

Example desired configuration:

principals = {
  alice = {
    principal_type = "existing_user"
    authentication = "native"
    roles = [
      "analytics_readonly"
    ]
  }

  reporting_service = {
    principal_type = "iam"
    authentication = "iam"
    iam_role_arn = "arn:aws:iam::<account>:role/reporting-role"
    roles = [
      "analytics_readonly"
    ]
  }
}

roles = {
  analytics_readonly = {
    database = "analytics"
    schemas = ["sales", "customer"]

    privileges = {
      schema = ["USAGE"]
      tables = ["SELECT"]
      views  = ["SELECT"]
    }
  }
}

The data structure must be extensible.

============================================================
3. NON-DESTRUCTIVE REQUIREMENTS
============================================================

This requirement is CRITICAL.

The module must NEVER:

- create a Redshift cluster
- modify a Redshift cluster
- resize a Redshift cluster
- delete a Redshift cluster
- change Redshift networking
- change security groups
- change subnet groups
- change parameter groups
- modify encryption
- change cluster IAM roles
- change maintenance configuration
- drop existing databases
- drop existing schemas
- drop existing tables
- drop existing views
- drop existing users
- drop existing groups
- modify existing user passwords
- revoke permissions Terraform did not create
- modify PUBLIC privileges
- modify default privileges unless explicitly enabled
- modify existing role membership outside the requested scope
- automatically execute terraform destroy

Reference existing AWS resources using Terraform data sources wherever
possible.

Example:

data "aws_redshift_cluster" "existing" {
  cluster_identifier = var.cluster_identifier
}

DO NOT define:

resource "aws_redshift_cluster" ...

The Redshift cluster must NEVER become owned by this Terraform state.

Use a SEPARATE Terraform state dedicated to Redshift access provisioning.

============================================================
4. OWNERSHIP MODEL
============================================================

Implement an explicit ownership boundary.

Terraform should manage only:

- access definitions listed in the access configuration
- module-created Redshift RBAC roles
- module-created role memberships
- explicitly approved database users
- explicitly approved grants

Terraform must NOT assume ownership of unrelated existing objects.

Support:

create_user = false

as the default.

Existing users should normally be referenced rather than recreated.

Also support:

manage_role = true/false
manage_grants = true/false
create_user = true/false

Avoid implicit ownership.

============================================================
5. SAFE OFFBOARDING
============================================================

Removing a user from configuration MUST NOT automatically DROP USER.

Default behavior should be:

remove Terraform-managed role membership / access

NOT:

DROP USER

Provide:

deprovision_mode = "revoke_access"

Do not implement destructive user deletion unless a separate explicit
feature flag exists.

If destructive functionality exists at all, require:

allow_user_drop = false

by default.

============================================================
6. REDSHIFT SQL EXECUTION
============================================================

Prefer supported AWS mechanisms.

Investigate the latest official HashiCorp AWS provider and AWS Redshift
documentation before generating code.

Consider:

aws_redshiftdata_statement

and Amazon Redshift Data API for executing access SQL against the existing
cluster/workgroup.

Determine whether the target is:

- provisioned Redshift cluster
OR
- Redshift Serverless

Do not assume one.

Generate separate handling when required.

Do not invent Terraform provider resources that do not exist.

The SQL execution layer must support statements such as:

CREATE ROLE
CREATE USER
GRANT ROLE
REVOKE ROLE
GRANT USAGE ON SCHEMA
GRANT SELECT
GRANT INSERT
GRANT UPDATE
GRANT DELETE

Only include CREATE USER when explicitly requested.

SQL must be safely generated.

Validate identifiers.

Prevent SQL injection from Terraform input variables.

============================================================
7. IDEMPOTENCY
============================================================

The implementation must be safe when run repeatedly.

Before creating database users or database roles, determine whether they
already exist.

Do not blindly execute CREATE USER or CREATE ROLE against an existing
environment.

Add preflight discovery against Redshift system views.

Examples of objects to inspect where appropriate:

- database users
- roles
- role grants
- schemas
- tables
- existing permissions

Separate:

DISCOVERY
DESIRED STATE
CHANGE SET
APPLY

If the AWS provider's Redshift Data API statement resource cannot provide
true Terraform-native drift detection for database grants, document this
limitation explicitly rather than pretending that it does.

Implement a read-only validation/drift-check stage where practical.

============================================================
8. PERMISSION MODEL
============================================================

Support configurable access such as:

DATABASE:
- CONNECT / applicable Redshift permissions

SCHEMA:
- USAGE
- CREATE

TABLE:
- SELECT
- INSERT
- UPDATE
- DELETE

VIEW:
- SELECT

ROLE:
- role membership

SYSTEM PERMISSIONS:
Only when explicitly approved.

IAM ASSUMEROLE:
Only as a separate optional feature.

Do not grant SUPERUSER.

Do not grant ALL PRIVILEGES by default.

Follow least privilege.

============================================================
9. EXISTING OBJECT PROTECTION
============================================================

Add automated checks preventing dangerous SQL.

CI must fail if generated SQL contains unapproved statements such as:

DROP DATABASE
DROP SCHEMA
DROP TABLE
DROP VIEW
TRUNCATE
ALTER DATABASE
ALTER TABLE
ALTER CLUSTER
DROP USER
DROP ROLE

unless explicitly allow-listed for a controlled administrative operation.

For this access provisioning repository, DROP statements should normally
be completely prohibited.

Also prevent:

REVOKE ... FROM PUBLIC

unless explicitly approved because this could change the existing
security posture.

============================================================
10. TERRAFORM MODULE STRUCTURE
============================================================

Generate approximately this structure:

terraform-redshift-access/
|
├── modules/
│   └── redshift-access/
│       ├── main.tf
│       ├── variables.tf
│       ├── locals.tf
│       ├── outputs.tf
│       ├── versions.tf
│       └── sql/
│           ├── create_role.sql.tftpl
│           ├── create_user.sql.tftpl
│           ├── grant_role.sql.tftpl
│           ├── revoke_role.sql.tftpl
│           └── grants.sql.tftpl
|
├── environments/
│   ├── dev/
│   │   ├── main.tf
│   │   ├── backend.tf
│   │   └── access.tfvars
│   ├── test/
│   └── prod/
|
├── scripts/
│   ├── preflight.sh
│   ├── validate-access.sh
│   └── verify-access.sh
|
├── policies/
│   └── terraform-redshift-access-policy.json
|
├── tests/
|
├── README.md
└── CI/CD configuration

Adjust this structure if there is a technically stronger approach.

============================================================
11. CI/CD
============================================================

Implement the following pipeline:

Pull Request

terraform fmt -check
    ↓
terraform init
    ↓
terraform validate
    ↓
security/static checks
    ↓
Redshift read-only preflight
    ↓
validate requested users/roles/schemas
    ↓
validate generated SQL
    ↓
block destructive statements
    ↓
terraform plan
    ↓
publish plan
    ↓
peer review

Merge to protected branch

retrieve previously reviewed configuration
    ↓
terraform init
    ↓
terraform plan
    ↓
production approval
    ↓
terraform apply
    ↓
verify Redshift access
    ↓
audit result

Production must require manual approval.

Never automatically run terraform destroy.

Use workload identity / OIDC for CI authentication if supported by the
chosen CI platform rather than storing long-lived AWS access keys.

============================================================
12. PIPELINE IAM PERMISSIONS
============================================================

Generate a LEAST-PRIVILEGE IAM policy for the Terraform CI/CD execution role.

Evaluate whether it needs:

redshift:DescribeClusters

redshift-data:ExecuteStatement
redshift-data:BatchExecuteStatement
redshift-data:DescribeStatement
redshift-data:GetStatementResult

and, depending on authentication:

redshift:GetClusterCredentials

OR

redshift:GetClusterCredentialsWithIAM

If Secrets Manager is required:

secretsmanager:GetSecretValue

If the secret uses a customer-managed KMS key:

kms:Decrypt

If CI assumes a deployment role:

sts:AssumeRole

Scope IAM resources and conditions as tightly as AWS permits.

Do NOT use:

Action = "*"
Resource = "*"

unless AWS requires Resource="*" for a particular action, in which case
explain why and use conditions to narrow the permission where possible.

============================================================
13. REDSHIFT DATABASE PERMISSIONS FOR TERRAFORM
============================================================

Determine the minimum Redshift database privileges required by the
Terraform execution identity.

Separate permissions into:

A. Role-only provisioning

Required capabilities may include:
- ability to grant approved Redshift roles
- appropriate GRANT OPTION / role administration privileges

B. Creating Redshift roles

Potential requirement:
- CREATE ROLE

C. Creating users

Potential requirement:
- CREATE USER

D. Managing object permissions

Terraform execution identity must have sufficient ownership / grant
authority for the target schemas/tables.

Do NOT default to SUPERUSER.

If Redshift sys:secadmin is considered, explain that it is broader than
necessary and provide a least-privilege alternative if possible.

============================================================
14. SECRETS
============================================================

Never include passwords in:

terraform.tfvars
variables with plaintext defaults
Terraform outputs
Git
CI environment files
logs

Mark any sensitive variables:

sensitive = true

But also explain that sensitive=true only hides values from output and does
not by itself prevent values from being stored in Terraform state.

Prefer IAM temporary authentication or Secrets Manager.

============================================================
15. VALIDATION
============================================================

Implement Terraform variable validation.

Validate:

principal_type
authentication_mode
IAM ARN format
role names
database names
schema names
allowed privileges

Use allowlists such as:

allowed_table_privileges = [
  "SELECT",
  "INSERT",
  "UPDATE",
  "DELETE"
]

Reject unknown privileges.

============================================================
16. ENVIRONMENT ISOLATION
============================================================

Separate DEV / TEST / PROD configuration.

Prefer separate state files.

Do not allow a DEV Terraform execution role to modify PROD access.

Support account/cluster/database allowlisting.

Add validation confirming that:

AWS account
AWS region
Redshift cluster/workgroup
database
environment

match the expected deployment target before apply.

============================================================
17. OUTPUTS
============================================================

Do NOT output credentials.

Safe outputs may include:

- provisioned principal names
- assigned Redshift roles
- target database
- target schemas
- authentication mode
- IAM identity ARN
- execution audit metadata

============================================================
18. TESTING
============================================================

Generate tests covering:

existing native user
new native user
IAM identity
multiple roles
multiple schemas
read-only user
read/write user
invalid privilege
invalid IAM ARN
unknown role
unknown schema
duplicate user
duplicate role
existing user collision
attempted destructive SQL
empty configuration
removal of role membership
production approval control

============================================================
19. DOCUMENTATION
============================================================

README must explain:

architecture
authentication vs authorization
IAM authentication
native Redshift users
IAM Identity Center/federation option
Redshift RBAC
ASSUMEROLE distinction
module input format
example configurations
onboarding
offboarding
CI/CD process
Terraform state ownership
rollback
drift detection
limitations
required AWS IAM permissions
required Redshift database permissions
security safeguards

============================================================
20. MOST IMPORTANT SAFETY RULE
============================================================

Assume the existing Redshift environment is business critical.

No existing resource may be modified merely because Terraform discovers it.

DISCOVERY DOES NOT MEAN OWNERSHIP.

The module must explicitly know which principals and grants it owns.

When uncertain whether an existing object should be modified:

FAIL SAFELY

and require manual intervention instead of changing it.

Before generating code, state all assumptions and identify any unanswered
questions that materially change the design.
```

## Recommended process

```mermaid
flowchart TD
    A[Access Request] --> B[Identify Principal]

    B --> C{Authentication Type}

    C -->|IAM Identity| D[IAM / Temporary Redshift Authentication]
    C -->|Existing DB User| E[Reference Existing Redshift User]
    C -->|New Native User| F{Creation Explicitly Approved?}
    C -->|Identity Center / IdP| G[Federated Identity Mapping]

    F -->|No| X[Fail Request]
    F -->|Yes| H[Create Managed DB User]

    D --> I[Determine Required Redshift RBAC Role]
    E --> I
    G --> I
    H --> I

    I --> J[Validate Database / Schema / Privileges]
    J --> K[Read Existing Redshift State]

    K --> L{Conflict or Unsafe Change?}

    L -->|Yes| M[Fail and Require Review]
    L -->|No| N[Generate Access Change Set]

    N --> O[Terraform Plan]
    O --> P[Peer / Production Approval]
    P --> Q[Terraform Apply]

    Q --> R[Grant Redshift Role]
    R --> S[Verify Effective Permissions]
    S --> T[Audit Result]
```

Redshift RBAC is well suited to this because permissions can be granted to roles and those roles assigned to users, rather than maintaining large sets of individual user grants.

## Module architecture

```mermaid
flowchart LR
    TF[Terraform Root Module]

    TF --> ENV[Environment Configuration]
    TF --> DS[Existing Redshift Data Source]
    TF --> AM[Access Manifest]

    DS -. Read Only .-> RS[(Existing Redshift)]

    AM --> PM[Principal Module]
    AM --> RM[RBAC Role Module]
    AM --> GM[Grant Module]

    PM --> AUTH{Authentication}
    AUTH --> IAM[IAM Identity]
    AUTH --> NATIVE[Existing / Managed DB User]
    AUTH --> IDC[Identity Center / IdP]

    RM --> ROLE[Redshift RBAC Roles]

    IAM --> ROLE
    NATIVE --> ROLE
    IDC --> ROLE

    ROLE --> GM

    GM --> DB[Database Grants]
    GM --> SCHEMA[Schema Grants]
    GM --> TABLE[Table / View Grants]

    DB --> API[Redshift Data API / Approved SQL Executor]
    SCHEMA --> API
    TABLE --> API

    API --> RS

    IAMROLE[Existing AWS IAM Roles]
    IAMROLE -. Reference Only .-> IAM

    style RS stroke-width:3px
```

The official AWS provider exposes `aws_redshiftdata_statement` for executing Redshift Data API SQL, so it is a viable mechanism to investigate for this access-only layer.

There is an important architectural caveat: **executing SQL through a Terraform statement resource is not the same thing as Terraform having a first-class model of every database grant.** I would therefore include an explicit discovery/verification stage instead of assuming Terraform state alone provides complete Redshift permission-drift detection.

## CI/CD flow

```mermaid
flowchart TD
    A[Developer Updates Access Manifest] --> B[Pull Request]

    B --> C[terraform fmt -check]
    C --> D[terraform init]
    D --> E[terraform validate]

    E --> F[Static / Security Validation]

    F --> G[Authenticate to AWS using CI Role]

    G --> H[Read-only Redshift Preflight]

    H --> I[Check Existing Users]
    H --> J[Check Existing Roles]
    H --> K[Check Target Schemas]
    H --> L[Check Existing Grants]

    I --> M[Generate Desired Change Set]
    J --> M
    K --> M
    L --> M

    M --> N{Destructive SQL Detected?}

    N -->|Yes| X[Pipeline FAIL]
    N -->|No| O[terraform plan]

    O --> P[Publish Plan]
    P --> Q[Peer Review]
    Q --> R[Merge Protected Branch]

    R --> S[Production Plan]

    S --> T{Manual Approval}

    T -->|Rejected| U[Stop]
    T -->|Approved| V[terraform apply]

    V --> W[Verify Redshift Role Membership]
    W --> Y[Verify Effective Permissions]
    Y --> Z[Record Audit Result]
```

The Redshift Data API supports both individual and batched statement execution, and batch statements can execute transactionally, which is useful when applying logically grouped access changes.

## Access model

```mermaid
flowchart TD
    USER[User / Application]

    USER --> AUTH{Authentication}

    AUTH -->|IAM| IAM[IAM Identity / Role]
    AUTH -->|SSO| IDC[IAM Identity Center / IdP]
    AUTH -->|Native| DBUSER[Redshift DB User]

    IAM --> TEMP[Temporary DB Credentials]
    IDC --> EXT[External Identity]
    DBUSER --> LOGIN[Native DB Authentication]

    TEMP --> PRINCIPAL[Redshift Principal]
    EXT --> PRINCIPAL
    LOGIN --> PRINCIPAL

    PRINCIPAL --> ROLE1[Analytics Read Only]
    PRINCIPAL --> ROLE2[Analytics Read Write]
    PRINCIPAL --> ROLE3[ETL Role]

    ROLE1 --> S1[Schema USAGE]
    ROLE1 --> T1[SELECT Tables / Views]

    ROLE2 --> S2[Schema USAGE]
    ROLE2 --> T2[SELECT / INSERT / UPDATE / DELETE]

    ROLE3 --> S3[ETL Permissions]

    ROLE3 -. Optional .-> AR[ASSUMEROLE]
    AR --> AWS[S3 / Other AWS Services]
```

That last branch is intentionally separate: Redshift `ASSUMEROLE` determines whether a database principal can use an IAM role for operations such as `COPY`, `UNLOAD`, external functions, or model-related operations; it is not the same as IAM login authentication.

# Terraform execution access

I would split the Terraform permissions into **AWS IAM permissions** and **Redshift database privileges**.

### AWS IAM role used by CI/CD

Likely baseline:

```text
redshift:DescribeClusters

redshift-data:ExecuteStatement
redshift-data:BatchExecuteStatement
redshift-data:DescribeStatement
redshift-data:GetStatementResult
```

Depending on the authentication model:

```text
redshift:GetClusterCredentials
```

or:

```text
redshift:GetClusterCredentialsWithIAM
```

If a Secrets Manager credential is used:

```text
secretsmanager:GetSecretValue
```

and potentially:

```text
kms:Decrypt
```

for a customer-managed KMS key.

If the CI identity assumes a deployment role:

```text
sts:AssumeRole
```

The Data API requires IAM authorization; AWS recommends using IAM roles and supports policies around statement/session ownership.

`GetClusterCredentialsWithIAM` maps the resulting database user 1:1 to the source IAM identity and provides temporary credentials.

### Database privileges needed by the Terraform execution identity

The answer depends on exactly what you decide Terraform owns.

```text
If Terraform ONLY assigns existing roles:
    Permission to grant those specific roles

If Terraform creates Redshift RBAC roles:
    CREATE ROLE
    + ability to grant relevant object permissions

If Terraform creates database users:
    CREATE USER
    + role-grant permissions

If Terraform grants schema/table access:
    appropriate ownership / GRANT OPTION for those objects
```

Redshift restricts object permission management to appropriate owners/superusers or principals with delegated grant authority.

There is a built-in `sys:secadmin` role that can create/alter/drop users and roles and grant roles, but I would **not make it the default Terraform identity** because it also includes destructive user/role administration capabilities. Use narrowly delegated permissions where your Redshift administration model allows it.

# Pre-setup checklist

- [ ] Confirm whether this is **Redshift Provisioned** or **Redshift Serverless**.
- [ ] Confirm AWS account and region for each environment.
- [ ] Confirm cluster/workgroup identifier.
- [ ] Confirm database names.
- [ ] Confirm whether Redshift Data API is the approved execution mechanism.
- [ ] Inventory existing Redshift users.
- [ ] Inventory existing Redshift groups.
- [ ] Inventory existing Redshift RBAC roles.
- [ ] Inventory existing schema/table grants.
- [ ] Confirm whether RBAC roles already exist and should be reused.
- [ ] Confirm how users authenticate today.
- [ ] Confirm what the team means by “users with IAM role”.
- [ ] Determine whether IAM Identity Center / enterprise IdP is already configured.
- [ ] Identify native DB users that Terraform must reference but **not manage**.
- [ ] Identify whether Terraform is allowed to create new database users.
- [ ] Define read-only/read-write/ETL/admin access profiles.
- [ ] Define database → schema → object access matrix.
- [ ] Decide whether future tables automatically need permissions.
- [ ] Get explicit approval before modifying default privileges.
- [ ] Determine whether COPY/UNLOAD/Spectrum IAM roles are in scope.
- [ ] Keep `ASSUMEROLE` management separate from login authentication.
- [ ] Define naming convention for Terraform-managed Redshift roles.
- [ ] Define ownership tag/comment/naming pattern for module-managed objects.
- [ ] Use a dedicated Terraform state for Redshift access.
- [ ] Ensure the existing Redshift cluster is referenced only through a data source.
- [ ] Ensure existing IAM roles are data/reference inputs rather than Terraform-owned resources.
- [ ] Confirm CI/CD platform and AWS authentication method.
- [ ] Prefer CI OIDC/workload identity over long-lived AWS keys.
- [ ] Create a least-privilege Terraform execution IAM role.
- [ ] Create/delegate minimal Redshift database administrative permissions.
- [ ] Configure PR-based `terraform plan`.
- [ ] Require manual approval for production.
- [ ] Prohibit automatic `terraform destroy`.
- [ ] Add SQL validation blocking `DROP`, `TRUNCATE`, and infrastructure `ALTER`.
- [ ] Add preflight checks for existing users and roles.
- [ ] Add post-apply permission verification.
- [ ] Ensure passwords/secrets never appear in Git or Terraform outputs.
- [ ] Define offboarding as **revoke managed access**, not `DROP USER`.
- [ ] Define drift-detection process.
- [ ] Test the module in DEV before onboarding production users.
- [ ] Test rerunning the same configuration for idempotency.
- [ ] Test collision with an already-existing user.
- [ ] Test removal of a user from the access manifest.
- [ ] Document exact Terraform ownership boundaries.

# Questions to ask the Redshift/platform team before coding

These are the questions I would take into the design discussion:

## Environment

1. Is the target Redshift **provisioned or Serverless**?
2. How many clusters/workgroups and databases need this module?
3. Are DEV/UAT/PROD in separate AWS accounts?
4. Is Redshift Data API enabled/approved?
5. If Data API isn't used, where will the Terraform runner obtain network connectivity to Redshift?

## Existing authentication

6. How do existing users currently authenticate?
7. When you say *“user with IAM role,”* do you mean IAM authentication into Redshift, or permission to use an IAM role for `COPY/UNLOAD`?
8. Are users using `GetClusterCredentials`, `GetClusterCredentialsWithIAM`, DB passwords, Query Editor v2, SSO, JDBC/ODBC, or something else?
9. Is AWS IAM Identity Center configured?
10. Is there an enterprise IdP such as Entra ID/Okta?
11. Are native DB passwords still required for any applications?

## Existing authorization

12. Does Redshift currently use legacy **GROUPs**, newer RBAC **ROLEs**, or direct user grants?
13. Should Terraform reuse existing roles?
14. Is Terraform allowed to create new RBAC roles?
15. What are the standard access profiles—read-only, read-write, developer, ETL, admin?
16. Are permissions database-level, schema-level, table-level, or column-level?
17. Are row-level security or dynamic masking policies involved?
18. Should users automatically receive access to future tables?
19. Who currently owns the schemas/tables?
20. Who currently has `GRANT OPTION`?

## Terraform ownership

21. Should Terraform create users or **only provision access to existing users**?
22. For existing users, are we explicitly prohibited from altering passwords/user properties?
23. Should removing someone from Terraform revoke their managed role memberships?
24. Should Terraform ever be allowed to `DROP USER`? I recommend **no**.
25. Should Terraform ever delete RBAC roles? I recommend **no by default**.
26. How should manually created permissions be handled?
27. Should Terraform detect them but leave them untouched?
28. What naming convention identifies Terraform-owned roles?

## CI/CD

29. GitHub Actions, GitLab, Jenkins, Azure DevOps, Bitbucket, or another platform?
30. Is OIDC/workload federation available?
31. Is production apply manually approved?
32. Who approves access changes?
33. Does an access request/ticket number need to be attached to every PR?
34. Are plans retained as audit evidence?
35. Is there an existing Terraform backend/state convention?

## Security

36. Are IAM policies controlled by another platform/IAM team?
37. Can the Terraform execution role receive `CREATE USER`?
38. Can it receive `CREATE ROLE`?
39. Can specific Redshift roles be delegated using grant options instead?
40. Are Secrets Manager and KMS already available?
41. Are there requirements for credential expiry?
42. Are service accounts handled differently from human users?
43. Are cross-account IAM identities required?
44. Is `ASSUMEROLE` for S3/COPY/UNLOAD part of this project or a different workflow?

---

## Safest ownership boundary

The piece I would make very explicit in your design document is:

```text
EXISTING REDSHIFT
        │
        │ referenced
        ▼
Terraform Access Module
        │
        ├── Terraform-owned RBAC roles
        ├── Terraform-owned role memberships
        ├── Terraform-owned grants
        └── Explicitly Terraform-owned users (optional)

NOT OWNED:
        ├── Cluster
        ├── Workgroup / Namespace
        ├── Databases
        ├── Existing schemas
        ├── Existing tables/views
        ├── Networking
        ├── Existing IAM roles
        ├── Existing native users
        └── Existing permissions outside module scope
```

I would **not import the existing Redshift cluster into this Terraform state just to protect it**. Use a data source/reference instead. `prevent_destroy` is useful for resources Terraform actually owns, but avoiding ownership of the cluster entirely gives you a much cleaner boundary.

The resulting design principle is:

> **Discover existing resources, reference existing identities, manage only explicitly declared access, and never interpret discovery as Terraform ownership.**

That is the principle I would put at the top of this Redshift access module.
