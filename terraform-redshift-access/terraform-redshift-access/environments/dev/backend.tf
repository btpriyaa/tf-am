# backend.tf
#
# This state is DEDICATED to access provisioning and MUST remain separate
# from any state that owns the Redshift cluster/workgroup, networking, or
# other infrastructure. Never point this at the same key/table as the
# infrastructure state.

terraform {
  backend "s3" {
    # Concrete values supplied via -backend-config=backend.hcl in CI so
    # this file stays identical across environments; see backend.hcl.example.
    # bucket, key, region, dynamodb_table (or use_lockfile for S3-native
    # locking) are required.
  }
}
