# Jump host in a public subnet: SSH from laptop, run mongosh to replica set private IPs.

resource "aws_security_group" "bastion" {
  count = local.create_bastion ? 1 : 0

  name        = "${var.replica_set_name}-bastion"
  description = "SSH from operator; outbound to MongoDB members on 27017"
  vpc_id      = var.vpc_id

  egress {
    description      = "HTTPS for packages, MongoDB ports in VPC"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  dynamic "ingress" {
    for_each = local.create_bastion ? [true] : []
    content {
      description = "SSH from operator to bastion"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = var.bastion_allowed_ssh_cidr
    }
  }

  tags = {
    Name = "${var.replica_set_name}-bastion-sg"
  }
}

resource "aws_iam_role" "bastion" {
  count = local.create_bastion ? 1 : 0

  name_prefix        = "${var.replica_set_name}-bastion-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "bastion_ssm" {
  count = local.create_bastion ? 1 : 0

  role       = aws_iam_role.bastion[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "bastion" {
  count = local.create_bastion ? 1 : 0

  name_prefix = "${var.replica_set_name}-bastion-"
  role        = aws_iam_role.bastion[0].name
}

resource "aws_instance" "bastion" {
  count = local.create_bastion ? 1 : 0

  ami                         = data.aws_ami.al2023.id
  instance_type               = var.bastion_instance_type
  subnet_id                   = var.bastion_public_subnet_id
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.bastion[0].id]
  iam_instance_profile        = aws_iam_instance_profile.bastion[0].name
  key_name                    = local.ec2_ssh_key_name

  user_data = templatefile("${path.module}/templates/bastion_user_data_al2023.sh.tpl", {
    mongo_repo_series = "${var.mongodb_major}.0"
  })

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  monitoring = true

  tags = {
    Name        = "${var.replica_set_name}-bastion"
    MongoDBRole = "bastion"
    Role        = "bastion-jump"
  }

  depends_on = [terraform_data.bastion_subnet_vpc_check[0]]

  lifecycle {
    ignore_changes = [ami]
  }
}
