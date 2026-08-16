#!/usr/bin/env bash
# preflight.sh
#
# READ-ONLY discovery against the existing Redshift target via the
# Redshift Data API. Produces JSON describing what already exists so that
# CI can prune the desired-state config down to only what genuinely needs
# creating, BEFORE `terraform plan` ever runs. This script issues SELECT
# statements only - it has no code path that can mutate the cluster.
#
# Usage:
#   ./preflight.sh <provisioned|serverless> <cluster_id_or_workgroup> <database> [db_user] [secret_arn]
#
# Output: JSON on stdout:
#   {
#     "existing_roles": ["analytics_readonly", ...],
#     "existing_users": ["alice", ...],
#     "existing_role_grants": [{"user":"alice","role":"analytics_readonly"}, ...]
#   }

set -euo pipefail

TARGET_TYPE="${1:?target type required: provisioned|serverless}"
TARGET_ID="${2:?cluster identifier or workgroup name required}"
DATABASE="${3:?database name required}"
DB_USER="${4:-}"
SECRET_ARN="${5:-}"

if [[ "$TARGET_TYPE" == "provisioned" ]]; then
  TARGET_FLAG="--cluster-identifier ${TARGET_ID}"
elif [[ "$TARGET_TYPE" == "serverless" ]]; then
  TARGET_FLAG="--workgroup-name ${TARGET_ID}"
else
  echo "Invalid target type: ${TARGET_TYPE}" >&2
  exit 1
fi

AUTH_FLAG=""
if [[ -n "$SECRET_ARN" ]]; then
  AUTH_FLAG="--secret-arn ${SECRET_ARN}"
elif [[ -n "$DB_USER" ]]; then
  AUTH_FLAG="--db-user ${DB_USER}"
else
  echo "Either db_user (temporary credentials) or secret_arn (Secrets Manager) is required." >&2
  exit 1
fi

run_query() {
  local sql="$1"
  local statement_id
  statement_id=$(aws redshift-data execute-statement \
    ${TARGET_FLAG} ${AUTH_FLAG} \
    --database "${DATABASE}" \
    --sql "${sql}" \
    --query 'Id' --output text)

  # Poll until FINISHED or FAILED. CI should bound this with its own timeout.
  local status="STARTED"
  while [[ "$status" != "FINISHED" && "$status" != "FAILED" && "$status" != "ABORTED" ]]; do
    sleep 1
    status=$(aws redshift-data describe-statement --id "${statement_id}" --query 'Status' --output text)
  done

  if [[ "$status" != "FINISHED" ]]; then
    echo "Discovery query failed (status=${status}) for: ${sql}" >&2
    aws redshift-data describe-statement --id "${statement_id}" >&2
    exit 1
  fi

  aws redshift-data get-statement-result --id "${statement_id}"
}

roles_raw=$(run_query "SELECT role_name FROM svv_roles;")
users_raw=$(run_query "SELECT usename FROM pg_user WHERE usesysid > 1;")
# SVV_ROLE_GRANTS reports role membership (role granted TO a user or role).
# This is the correct system view for "which roles does this user have" -
# do not confuse with SVV_USER_GRANTS, which is object-level privileges.
grants_raw=$(run_query "SELECT granted_to, role_name FROM svv_role_grants WHERE granted_to_type = 'user';" 2>/dev/null || echo '{"Records":[]}')

python3 - "$roles_raw" "$users_raw" "$grants_raw" <<'PYEOF'
import json, sys

def extract_col(raw, col_index=0):
    data = json.loads(raw)
    out = []
    for rec in data.get("Records", []):
        val = rec[col_index].get("stringValue")
        if val is not None:
            out.append(val)
    return out

roles_raw, users_raw, grants_raw = sys.argv[1], sys.argv[2], sys.argv[3]

existing_roles = extract_col(roles_raw, 0)
existing_users = extract_col(users_raw, 0)

grants_data = json.loads(grants_raw)
existing_role_grants = []
for rec in grants_data.get("Records", []):
    try:
        user = rec[0]["stringValue"]
        role = rec[1]["stringValue"]
        existing_role_grants.append({"user": user, "role": role})
    except (KeyError, IndexError):
        continue

print(json.dumps({
    "existing_roles": existing_roles,
    "existing_users": existing_users,
    "existing_role_grants": existing_role_grants,
}, indent=2))
PYEOF
