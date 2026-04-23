data "aws_vpc" "selected" {
  id = var.vpc_id
}

# Standard AL2023 (full) only — NOT ECS-optimized (`al2023-ami-ecs-hvm-*`) or minimal (`al2023-ami-minimal-*`).
# A broad `al2023-ami-*-x86_64` filter can resolve to an ECS AMI as `most_recent`, which skips this stack's user-data behavior.
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*-kernel-*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}
