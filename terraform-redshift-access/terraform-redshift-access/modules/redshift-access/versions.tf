# =============================================================================
# versions.tf
# Pin providers. This module intentionally does NOT declare a backend -
# the calling environment (environments/dev|test|prod) owns state config,
# and that state is SEPARATE from any state that manages the Redshift
# cluster/workgroup itself. This module must never be run from, or
# imported into, the state that owns the cluster.
# =============================================================================

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40.0" # aws_redshiftdata_statement requires a recent 5.x
    }
    external = {
      source  = "hashicorp/external"
      version = ">= 2.3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6.0"
    }
  }
}
