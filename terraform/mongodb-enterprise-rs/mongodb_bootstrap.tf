# Optional initial admin user (SCRAM root on admin) + SSM delivery so the password is not embedded in EC2 user_data.

locals {
  mongodb_initial_root_password_effective = !var.mongodb_create_initial_root_user ? null : (
    var.mongodb_initial_root_password != null ? var.mongodb_initial_root_password : random_password.mongodb_initial_root[0].result
  )
}

resource "random_password" "mongodb_initial_root" {
  count = var.mongodb_create_initial_root_user && var.mongodb_initial_root_password == null ? 1 : 0

  length  = 32
  special = true
}

resource "aws_ssm_parameter" "mongodb_initial_root_password" {
  count = var.mongodb_create_initial_root_user ? 1 : 0

  name        = "${var.ssm_parameter_prefix}/${var.replica_set_name}/initialRootPassword"
  description = "Bootstrap password for ${var.mongodb_initial_root_username} (root role on admin). Rotated only by changing this parameter and the DB user."
  type        = "SecureString"
  value       = local.mongodb_initial_root_password_effective

  tags = {
    Name = "${var.replica_set_name}-initial-root-pw"
  }
}
