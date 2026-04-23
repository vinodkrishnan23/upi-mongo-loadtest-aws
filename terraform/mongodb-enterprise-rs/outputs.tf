locals {
  mongosh_seed_hostports = join(",", [for ip in local.mongo_private_ips : "${ip}:27017"])
}

output "replica_set_name" {
  value       = var.replica_set_name
  description = "replication.replSetName on each member."
}

output "member_private_ips" {
  value       = local.mongo_private_ips
  description = "Static private IPs (cidrhost in each subnet); identical order to instances."
}

output "member_public_ips" {
  value       = [for i in aws_instance.mongodb : i.public_ip]
  description = "Assigned public IPv4 when associate_public_ip_address is true and subnet routes to an IGW; else empty string per instance."
}

output "ssm_keyfile_parameter_name" {
  value       = aws_ssm_parameter.mongodb_keyfile.name
  description = "SecureString parameter holding the shared keyFile material (cluster + SCRAM paths reference it indirectly)."
}

output "ec2_ssh_key_pair_name" {
  value       = local.ec2_ssh_key_name
  description = "EC2 key pair name in use (existing key_name or Terraform-managed from ssh_public_key_file)."
}

output "member_ids" {
  value       = [for i in aws_instance.mongodb : i.id]
  description = "EC2 instance IDs for the three members."
}

output "member_subnet_ids" {
  value       = var.subnet_ids
  description = "Subnets used (one node per subnet / AZ)."
}

output "member_availability_zones" {
  value       = [for s in var.subnet_ids : data.aws_subnet.one_per_member[s].availability_zone]
  description = "One member per AZ when subnets differ by AZ."
}

output "security_group_id" {
  value       = aws_security_group.mongodb.id
  description = "Security group for mongod and inter-member traffic."
}

output "bastion_public_ip" {
  value       = local.create_bastion ? aws_instance.bastion[0].public_ip : null
  description = "Elastic public IPv4 of the jump host when bastion_public_subnet_id is set."
}

output "bastion_connection_hint" {
  value = local.create_bastion ? join("", [
    "SSH: ssh -i your-key.pem ec2-user@",
    aws_instance.bastion[0].public_ip,
    " — then mongosh to replica set ${var.replica_set_name} using member_private_ips (host:port list: ",
    join(",", [for ip in local.mongo_private_ips : "${ip}:27017"]),
    "). Create a SCRAM user before auth-required client access.",
  ]) : null
  description = "Example flow from laptop to mongosh on the bastion toward private members."
}

output "mongodb_authorization_note" {
  value       = "authorization is enabled with a shared keyFile (SSM). When mongodb_create_initial_root_user is true, node 0 bootstraps rs.initiate and creates the configured admin user (password in SSM initialRootPassword). Otherwise create SCRAM users yourself; keyFile is for inter-member auth, not your app password."
  description = "Post-deploy user management."
}

output "mongodb_initial_root_password_ssm_parameter" {
  value       = length(aws_ssm_parameter.mongodb_initial_root_password) > 0 ? aws_ssm_parameter.mongodb_initial_root_password[0].name : null
  description = "SSM SecureString name for the bootstrap root password (when mongodb_create_initial_root_user is true)."
}

output "mongosh_initial_root_uri" {
  sensitive   = true
  description = "mongosh URI with embedded credentials (URL-encoded password). Not printed in full on apply; run: terraform output -raw mongosh_initial_root_uri"
  value = var.mongodb_create_initial_root_user ? format(
    "mongosh \"mongodb://%s:%s@%s/?authSource=admin&replicaSet=%s\"",
    var.mongodb_initial_root_username,
    urlencode(local.mongodb_initial_root_password_effective),
    local.mongosh_seed_hostports,
    var.replica_set_name
  ) : null
}

output "mongosh_initial_root_uri_password_prompt" {
  description = "mongosh seed list without embedding the password (mongosh prompts for password)."
  value = var.mongodb_create_initial_root_user ? format(
    "mongosh \"mongodb://%s/?authSource=admin&replicaSet=%s\" --username %s",
    local.mongosh_seed_hostports,
    var.replica_set_name,
    var.mongodb_initial_root_username
  ) : null
}

output "mongosh_initial_root_uri_hint" {
  description = "How to print the sensitive full URI after apply."
  value       = var.mongodb_create_initial_root_user ? "terraform output -raw mongosh_initial_root_uri" : null
}

output "mongosh_after_apply_summary" {
  description = "Printed at end of apply (no secrets): seed list, replica set name, and how to print the full mongosh URI."
  value = var.mongodb_create_initial_root_user ? join("\n", [
    "MongoDB bootstrap user: ${var.mongodb_initial_root_username} (authSource=admin, root role).",
    "Password: SSM parameter ${aws_ssm_parameter.mongodb_initial_root_password[0].name} or terraform output -raw mongosh_initial_root_uri (URI includes password).",
    "Password prompt (no URI password):",
    format(
      "  mongosh \"mongodb://%s/?authSource=admin&replicaSet=%s\" --username %s",
      local.mongosh_seed_hostports,
      var.replica_set_name,
      var.mongodb_initial_root_username
    ),
  ]) : null
}

output "mongodb_x509_cluster_auth_note" {
  value       = "x.509 for clusterAuthenticationMode (instead of keyFile) requires member and client TLS certificates, net.tls.* and security.clusterCAFile / PEM paths — rotate manually; this stack provisions keyFile-based internal auth only."
  description = "If you migrate to x.509, replace security.keyFile with clusterFile + TLS config per MongoDB TLS tutorial."
}

output "thp_numa_notes" {
  value       = "MongoDB 8.x: enable-transparent-huge-pages.service matches TCMalloc doc. NUMA: numactl --interleave=all in mongod drop-in per Production Notes (disable numad; vm.zone_reclaim_mode=0). For tuned on RHEL variants, add a custom profile so THP stays enabled."
  description = "Aligns OS tuning with current manual; verify after upgrades."
}
