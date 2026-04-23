resource "aws_security_group" "mongodb" {
  name        = "${var.replica_set_name}-mongodb"
  description = "MongoDB replica set members + clients (production: tighten to least privilege)."
  vpc_id      = var.vpc_id

  egress {
    description      = "Allow all outbound (NAT for updates, DNS, AWS API)"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  ingress {
    description = "Inter-replica traffic (27017)"
    from_port   = 27017
    to_port     = 27017
    protocol    = "tcp"
    self        = true
  }

  dynamic "ingress" {
    for_each = var.mongodb_client_cidr
    content {
      description = "Application / ops clients to mongod"
      from_port   = 27017
      to_port     = 27017
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  dynamic "ingress" {
    for_each = var.allowed_ssh_cidr == null ? [] : [true]
    content {
      description = "SSH (prefer SSM Session Manager instead)"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = var.allowed_ssh_cidr
    }
  }

  # Inlined on purpose: separate aws_security_group_rule + inline ingress on the same SG is a known
  # failure mode (rules can be dropped on apply). Bastion must use the SG created in bastion.tf.
  dynamic "ingress" {
    for_each = local.create_bastion ? [1] : []
    content {
      description     = "mongod from bastion (mongosh)"
      from_port       = 27017
      to_port         = 27017
      protocol        = "tcp"
      security_groups = [aws_security_group.bastion[0].id]
    }
  }

  dynamic "ingress" {
    for_each = local.create_bastion ? [1] : []
    content {
      description     = "SSH from bastion SG (same key as EC2; jump host must be this bastion or add allowed_ssh_cidr)"
      from_port       = 22
      to_port         = 22
      protocol        = "tcp"
      security_groups = [aws_security_group.bastion[0].id]
    }
  }

  dynamic "ingress" {
    for_each = var.mongodb_ssh_allowed_from_vpc ? [1] : []
    content {
      description = "SSH from VPC primary CIDR (alternate jump hosts without bastion SG)"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [data.aws_vpc.selected.cidr_block]
    }
  }

  tags = {
    Name = "${var.replica_set_name}-mongodb-sg"
  }
}

data "aws_security_group" "additional_by_name" {
  count = var.additional_security_group_name != null ? 1 : 0

  name   = var.additional_security_group_name
  vpc_id = var.vpc_id
}

locals {
  # EC2 gets the module SG plus any extras (by name + optional extra IDs).
  ec2_extra_security_group_ids = concat(
    var.additional_security_group_ids,
    var.additional_security_group_name != null ? [data.aws_security_group.additional_by_name[0].id] : []
  )
}
