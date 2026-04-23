locals {
  member_count = 3
  # Enterprise yum path is the release *line* (e.g. 8.0), not mongodb_version (8.3). The 8.3/ path has no mongodb-enterprise metapackage.
  # https://www.mongodb.com/docs/manual/tutorial/install-mongodb-enterprise-on-amazon/
  mongodb_enterprise_yum_line = "${var.mongodb_major}.0"
  # WiredTiger cache ~50% RAM minus margin (MongoDB production notes).
  wiredtiger_cache_gb = floor(0.5 * 64 - 1)
  # Stable private IPs in each subnet (no circular dependency with instance self-reference).
  mongo_private_ips = [
    for i in range(local.member_count) : cidrhost(
      data.aws_subnet.one_per_member[var.subnet_ids[i]].cidr_block,
      var.mongodb_private_ip_hostnum
    )
  ]
  # Prefer Terraform-managed key pair from ssh_public_key_file; else existing AWS key pair name.
  ec2_ssh_key_name = var.ssh_public_key_file != null ? aws_key_pair.managed[0].key_name : var.key_name

  member_display_names = var.member_instance_names != null ? var.member_instance_names : [
    for i in range(local.member_count) : "${var.replica_set_name}-mongodb-${i + 1}"
  ]
}

resource "aws_ebs_volume" "data" {
  count = local.member_count

  availability_zone = data.aws_subnet.one_per_member[var.subnet_ids[count.index]].availability_zone
  size              = var.data_volume_size_gb
  type              = var.data_volume_type
  iops              = var.data_volume_type == "gp3" && var.data_volume_iops != null ? var.data_volume_iops : null
  throughput        = var.data_volume_type == "gp3" && var.data_volume_throughput != null ? var.data_volume_throughput : null
  encrypted         = true

  tags = {
    Name = "${local.member_display_names[count.index]}-data"
    Role = "mongodb-data"
  }
}

resource "aws_instance" "mongodb" {
  count = local.member_count

  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_ids[count.index]
  private_ip                  = local.mongo_private_ips[count.index]
  associate_public_ip_address = var.associate_public_ip_address
  vpc_security_group_ids      = concat([aws_security_group.mongodb.id], local.ec2_extra_security_group_ids)
  iam_instance_profile        = aws_iam_instance_profile.mongodb.name
  key_name                    = local.ec2_ssh_key_name

  depends_on = [
    aws_iam_role_policy.mongodb_ssm_keyfile,
    aws_ssm_parameter.mongodb_keyfile,
    aws_ssm_parameter.mongodb_initial_root_password,
  ]

  # Plain script string; AWS provider base64-encodes user_data (avoid double-encoding with base64encode()).
  user_data = templatefile("${path.module}/templates/user_data_al2023.sh.tpl", {
    aws_region                         = var.aws_region
    mongo_major                        = var.mongodb_major
    mongodb_version                    = var.mongodb_version
    mongodb_enterprise_yum_line        = local.mongodb_enterprise_yum_line
    data_device                        = "/dev/sdf"
    mongo_dbpath                       = "/data/mongo"
    replica_set_name                   = var.replica_set_name
    node_index                         = count.index
    is_init_node                       = count.index == 0
    wiredtiger_cache_gb                = local.wiredtiger_cache_gb
    mongod_bind_ip                     = var.mongod_bind_ip
    ssm_keyfile_parameter              = aws_ssm_parameter.mongodb_keyfile.name
    ssm_initial_root_password_parameter = length(aws_ssm_parameter.mongodb_initial_root_password) > 0 ? aws_ssm_parameter.mongodb_initial_root_password[0].name : ""
    mongodb_create_initial_root_user       = var.mongodb_create_initial_root_user
    mongodb_initial_root_username          = var.mongodb_initial_root_username
    mongodb_bootstrap_peer_stabilize_seconds = var.mongodb_bootstrap_peer_stabilize_seconds
    numa_interleave                        = var.mongod_numa_interleave
    mongo_member_0                     = local.mongo_private_ips[0]
    mongo_member_1                     = local.mongo_private_ips[1]
    mongo_member_2                     = local.mongo_private_ips[2]
    repo_username                      = var.mongodb_enterprise_repo_username
    repo_password                      = var.mongodb_enterprise_repo_password
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    delete_on_termination = true
    encrypted             = true
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  monitoring = true

  tags = {
    Name              = local.member_display_names[count.index]
    MongoMemberIndex  = count.index
    AvailabilityZone  = data.aws_subnet.one_per_member[var.subnet_ids[count.index]].availability_zone
    ReplicationSubnet = var.subnet_ids[count.index]
  }

  lifecycle {
    ignore_changes = [ami]
  }
}

resource "aws_volume_attachment" "data" {
  count = local.member_count

  device_name  = "/dev/sdf"
  volume_id    = aws_ebs_volume.data[count.index].id
  instance_id  = aws_instance.mongodb[count.index].id
  force_detach = false
}
