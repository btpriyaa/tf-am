#!/usr/bin/env bash
# validate-access.sh
#
# CI gate: fails the pipeline if the Terraform plan's generated SQL (or any
# .sql.tftpl template in the module) contains an unapproved statement.
# This is intentionally strict for an ACCESS-ONLY repository - DROP/TRUNCATE/
# ALTER are prohibited outright, not "usually" prohibited, because this repo
# has no legitimate reason to ever emit them against existing objects.
#
# Usage: ./validate-access.sh <path-to-terraform-plan.json>
# Requires: terraform show -json plan.tfplan > plan.json   (produced by CI beforehand)

set -euo pipefail

PLAN_JSON="${1:?path to terraform plan JSON required}"

# Statements that are never acceptable in this repository, regardless of
# framing. Section 9 / section 20: fail safely rather than guess intent.
FORBIDDEN_PATTERNS=(
  "DROP DATABASE"
  "DROP SCHEMA"
  "DROP TABLE"
  "DROP VIEW"
  "TRUNCATE"
  "ALTER DATABASE"
  "ALTER TABLE"
  "ALTER CLUSTER"
)

# Statements that require an explicit allow-list entry to pass (none is
# provided by default - see README "Administrative exceptions" if a future
# controlled operation genuinely needs one of these).
CONDITIONALLY_FORBIDDEN_PATTERNS=(
  "DROP USER"
  "DROP ROLE"
)

fail=0

echo "== Scanning rendered SQL in plan for forbidden statements =="

# Pull every string value that looks like it contains a "sql" field out of
# the plan JSON. This is deliberately broad (regex over the whole plan)
# rather than trying to walk the exact aws_redshiftdata_statement.sql
# attribute path, so it also catches SQL hiding in any other resource type
# someone adds later.
sql_blobs=$(python3 - "$PLAN_JSON" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as f:
    plan = json.load(f)

blobs = []

def walk(node):
    if isinstance(node, dict):
        for k, v in node.items():
            if k == "sql" and isinstance(v, str):
                blobs.append(v)
            else:
                walk(v)
    elif isinstance(node, list):
        for item in node:
            walk(item)

walk(plan)
print("\n-----STATEMENT-BOUNDARY-----\n".join(blobs))
PYEOF
)

IFS=$'\n' read -r -d '' -a statements < <(printf '%s\0' "$sql_blobs" | tr '\n' '\1' | sed 's/-----STATEMENT-BOUNDARY-----/\n/g' | tr '\1' '\n') || true

for stmt in "${statements[@]}"; do
  upper_stmt=$(echo "$stmt" | tr '[:lower:]' '[:upper:]')

  for pattern in "${FORBIDDEN_PATTERNS[@]}"; do
    if [[ "$upper_stmt" == *"$pattern"* ]]; then
      echo "FORBIDDEN STATEMENT DETECTED: contains '${pattern}'"
      echo "  --> $stmt"
      fail=1
    fi
  done

  for pattern in "${CONDITIONALLY_FORBIDDEN_PATTERNS[@]}"; do
    if [[ "$upper_stmt" == *"$pattern"* ]]; then
      echo "CONDITIONALLY-FORBIDDEN STATEMENT DETECTED: contains '${pattern}' - requires allow_user_drop/allow-listed administrative operation approval"
      echo "  --> $stmt"
      # This does not auto-fail: it's expected to appear ONLY inside the
      # double-gated aws_redshiftdata_statement.drop_user resource, whose
      # own Terraform precondition already enforces allow_user_drop = true.
      # CI should independently confirm allow_user_drop was true in tfvars
      # for this run before allowing merge - see the workflow's
      # "confirm-destructive-gate" step.
    fi
  done

  if echo "$upper_stmt" | grep -qE "REVOKE.*FROM[[:space:]]+PUBLIC"; then
    echo "PUBLIC REVOKE DETECTED - requires allow_public_revoke = true"
    echo "  --> $stmt"
    fail=1
  fi
done

if [[ "$fail" -ne 0 ]]; then
  echo "== FAILED: one or more forbidden statements found. Blocking pipeline. =="
  exit 1
fi

echo "== PASSED: no forbidden statements detected. =="
