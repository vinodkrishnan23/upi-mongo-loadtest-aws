# Optional static credentials — leave all null to use the default chain (env vars, ~/.aws/credentials,
# SSO). For STS temporary keys, set all three: access key, secret key, session token.
# Prefer gitignored `*.auto.tfvars` for secrets (see README).

variable "aws_access_key_id" {
  description = "Optional IAM access key ID (pair with aws_secret_access_key; use aws_session_token for temporary creds)."
  type        = string
  default     = null
  nullable    = true
}

variable "aws_secret_access_key" {
  description = "Optional IAM secret access key."
  type        = string
  default     = null
  sensitive   = true
  nullable    = true
}

variable "aws_session_token" {
  description = "Optional session token for temporary credentials (STS/assumed role)."
  type        = string
  default     = null
  sensitive   = true
  nullable    = true
}
