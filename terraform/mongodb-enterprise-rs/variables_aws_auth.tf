# Optional static credentials — leave all null to use the default chain (env vars, ~/.aws/credentials,
# SSO, instance/assumed role). See README for tfvars / auto.tfvars patterns.

variable "aws_access_key_id" {
  description = "Optional IAM access key ID. Prefer AWS_ACCESS_KEY_ID env or aws_session_token flow for temporary creds."
  type        = string
  default     = null
}

variable "aws_secret_access_key" {
  description = "Optional IAM secret access key (pair with aws_access_key_id)."
  type        = string
  default     = null
  sensitive   = true
}

variable "aws_session_token" {
  description = "Optional session token for temporary credentials (STS/SSO export, assumed role)."
  type        = string
  default     = null
  sensitive   = true
}
