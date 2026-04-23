provider "aws" {
  region = var.aws_region

  # When null, the provider uses the standard credential chain (AWS_ACCESS_KEY_ID / AWS_PROFILE, SSO, etc.)
  access_key = var.aws_access_key_id
  secret_key = var.aws_secret_access_key
  token      = var.aws_session_token

  default_tags {
    tags = merge(var.extra_tags, {
      Project     = "mongodb-enterprise-rs"
      ManagedBy   = "terraform"
      Role        = "mongodb-replicaset"
      MongoDBRole = "data"
    })
  }
}

data "aws_subnet" "one_per_member" {
  for_each = toset(var.subnet_ids)
  id       = each.value
}

locals {
  # Enforce one subnet per AZ (production best practice: spread across AZs)
  subnet_azs = { for s in var.subnet_ids : s => data.aws_subnet.one_per_member[s].availability_zone }
  unique_azs = distinct(values(local.subnet_azs))

  create_bastion = var.bastion_public_subnet_id != null
}

resource "terraform_data" "subnet_az_check" {
  lifecycle {
    precondition {
      condition     = length(local.unique_azs) == 3
      error_message = "Each of the three subnets must be in a different Availability Zone (found ${length(local.unique_azs)} unique AZ(s))."
    }
  }
}

data "aws_subnet" "bastion" {
  count = local.create_bastion ? 1 : 0
  id    = var.bastion_public_subnet_id
}

resource "terraform_data" "bastion_subnet_vpc_check" {
  count = local.create_bastion ? 1 : 0

  lifecycle {
    precondition {
      condition     = data.aws_subnet.bastion[0].vpc_id == var.vpc_id
      error_message = "bastion_public_subnet_id must be a subnet in vpc_id."
    }
  }
}

check "bastion_ssh_when_enabled" {
  assert {
    condition = !local.create_bastion || (
      var.bastion_allowed_ssh_cidr != null && length(var.bastion_allowed_ssh_cidr) > 0
    )
    error_message = "When bastion_public_subnet_id is set, set bastion_allowed_ssh_cidr to your public IPv4 /32 (e.g. from curl -4 ifconfig.me)."
  }
}
