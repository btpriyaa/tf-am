output "provisioned_principals" {
  value = module.redshift_access.provisioned_principals
}
output "managed_roles" {
  value = module.redshift_access.managed_roles
}
output "apply_environment" {
  value = module.redshift_access.apply_environment
}
