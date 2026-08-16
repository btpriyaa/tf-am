variable "aws_region" {
  type = string
}
variable "expected_aws_account_id" {
  type = string
}
variable "redshift_target_type" {
  type = string
}
variable "cluster_identifier" {
  type    = string
  default = null
}
variable "workgroup_name" {
  type    = string
  default = null
}
variable "database_name" {
  type = string
}
variable "data_api_auth_mode" {
  type    = string
  default = "temporary_credentials"
}
variable "data_api_secret_arn" {
  type      = string
  default   = null
  sensitive = true
}
variable "data_api_db_user" {
  type    = string
  default = null
}
variable "roles" {
  type = any
}
variable "principals" {
  type = any
}
