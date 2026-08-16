#!/usr/bin/env bash
# verify-access.sh
#
# Post-apply, READ-ONLY verification that access was actually provisioned
# as intended. Run after `terraform apply` in the merge pipeline as an
# audit step. Exits non-zero if expected role/grant state is not observed,
# so a silently-failed Data API statement (e.g. one that FAILED
# asynchronously after Terraform considered it "applied") gets caught.
#
# Usage:
#   ./verify-access.sh <provisioned|serverless> <target_id> <database> <expected_state.json> [db_user] [secret_arn]
#
# expected_state.json shape:
#   { "roles": ["analytics_readonly"], "memberships": [{"user":"alice","role":"analytics_readonly"}] }

set -euo pipefail

TARGET_TYPE="${1:?}"
TARGET_ID="${2:?}"
DATABASE="${3:?}"
EXPECTED_STATE_FILE="${4:?}"
DB_USER="${5:-}"
SECRET_ARN="${6:-}"

DISCOVERY_JSON=$(./preflight.sh "$TARGET_TYPE" "$TARGET_ID" "$DATABASE" "$DB_USER" "$SECRET_ARN")

python3 - "$DISCOVERY_JSON" "$EXPECTED_STATE_FILE" <<'PYEOF'
import json, sys

discovery = json.loads(sys.argv[1])
with open(sys.argv[2]) as f:
    expected = json.load(f)

missing_roles = [r for r in expected.get("roles", []) if r not in discovery["existing_roles"]]

existing_pairs = {(g["user"], g["role"]) for g in discovery["existing_role_grants"]}
missing_memberships = [
    m for m in expected.get("memberships", [])
    if (m["user"], m["role"]) not in existing_pairs
]

if missing_roles or missing_memberships:
    print("VERIFICATION FAILED")
    if missing_roles:
        print("  Missing roles:", missing_roles)
    if missing_memberships:
        print("  Missing role memberships:", missing_memberships)
    sys.exit(1)

print("VERIFICATION PASSED: all expected roles and memberships are present.")
PYEOF
