check "ssh_ingress_configured" {
  assert {
    condition     = var.allowed_ssh_cidr_auto || length(var.allowed_ssh_cidr) > 0
    error_message = "Allow SSH from your IP: set allowed_ssh_cidr_auto = true (uses this machine's public IPv4 as a /32) or set allowed_ssh_cidr = [\"x.x.x.x/32\"]."
  }
}

check "aws_static_credentials_paired" {
  assert {
    condition = (
      (var.aws_access_key_id == null && var.aws_secret_access_key == null) ||
      (var.aws_access_key_id != null && var.aws_secret_access_key != null)
    )
    error_message = "Set both aws_access_key_id and aws_secret_access_key in tfvars (or a gitignored *.auto.tfvars), or leave both null to use the default AWS credential chain (env / profile / SSO)."
  }
}

provider "aws" {
  region = var.aws_region

  # When null, the provider uses the standard credential chain (AWS_ACCESS_KEY_ID / AWS_PROFILE, SSO, etc.)
  access_key = var.aws_access_key_id
  secret_key = var.aws_secret_access_key
  token      = var.aws_session_token

  # Avoid long IMDS timeouts on laptops when no instance role exists.
  skip_metadata_api_check = true

  default_tags {
    tags = merge(var.extra_tags, {
      Project   = "k6-runner"
      ManagedBy = "terraform"
      Role      = "load-generator"
    })
  }
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.1-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_key_pair" "managed" {
  count = var.ssh_public_key_file != null ? 1 : 0

  key_name_prefix = var.ec2_key_pair_name != null ? var.ec2_key_pair_name : "k6-runner-"
  public_key      = file(var.ssh_public_key_file)
}

locals {
  ec2_ssh_key_name = var.ssh_public_key_file != null ? aws_key_pair.managed[0].key_name : var.key_name
  # When auto: single /32 from Terraform runner. Otherwise explicit CIDRs from tfvars.
  allowed_ssh_cidr_effective = var.allowed_ssh_cidr_auto ? ["${chomp(data.http.terraform_runner_public_ipv4[0].response_body)}/32"] : var.allowed_ssh_cidr
}

data "http" "terraform_runner_public_ipv4" {
  count = var.allowed_ssh_cidr_auto ? 1 : 0
  url   = "https://checkip.amazonaws.com/"
}

resource "aws_security_group" "k6_runner" {
  name        = "k6-runner"
  description = "k6 runner host (SSH + outbound)"
  vpc_id      = var.vpc_id

  egress {
    description      = "Allow all outbound"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  ingress {
    description = "SSH to runner (your IP / explicit CIDRs)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = local.allowed_ssh_cidr_effective
  }

  tags = {
    Name = "k6-runner-sg"
  }
}

resource "aws_instance" "k6_runner" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  associate_public_ip_address = var.associate_public_ip_address
  vpc_security_group_ids      = [aws_security_group.k6_runner.id]
  key_name                    = local.ec2_ssh_key_name

  # When the bootstrap template (or embedded scripts) change, replace the instance so cloud-init runs again.
  user_data_replace_on_change = true
  user_data = templatefile("${path.module}/templates/user_data_al2023.sh.tpl", {
    k6_script_b64         = base64encode(file("${path.module}/../../demo/k6/payment-scenarios.js"))
    seed_script_b64       = base64encode(file("${path.module}/../../demo/seed/seed.mjs"))
    seed_package_json_b64 = base64encode(file("${path.module}/../../demo/seed/package.json"))
  })

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  monitoring = true

  tags = {
    Name = var.instance_name
  }

  lifecycle {
    ignore_changes = [ami]
  }
}

