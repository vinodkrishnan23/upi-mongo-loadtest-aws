# Inter-node cluster authentication uses a shared keyFile (MongoDB replica set tutorial).
# Stored in SSM Parameter Store; instances fetch at boot via IAM (no key material in user_data).

resource "random_password" "mongodb_keyfile" {
  length  = 756
  special = false
}

resource "aws_ssm_parameter" "mongodb_keyfile" {
  name        = "${var.ssm_parameter_prefix}/${var.replica_set_name}/keyFile"
  description = "MongoDB replica set shared keyFile (chmod 400 on nodes). Rotate by tainting this resource + re-applying."
  type        = "SecureString"
  value       = random_password.mongodb_keyfile.result

  tags = {
    Name = "${var.replica_set_name}-keyfile"
  }
}
