variable "aws_region" {
  description = "AWS region where the existing VPC and subnets live."
  type        = string
}

variable "vpc_id" {
  description = "Existing VPC where the MongoDB replica set will run."
  type        = string
}

variable "subnet_ids" {
  description = "Exactly three subnet IDs in this VPC, one per AZ, one member each. Often public subnets; keep associate_public_ip_address false so members have no public IPv4."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) == 3
    error_message = "Provide exactly three subnets (one node per subnet / AZ for HA)."
  }
}

variable "allowed_ssh_cidr" {
  description = "Optional CIDR allowed to SSH directly to MongoDB instances (set null to disable). For bastion-only access, leave null and use bastion_allowed_ssh_cidr."
  type        = list(string)
  default     = null
}

variable "mongodb_ssh_allowed_from_vpc" {
  description = "If true, allow TCP 22 from this VPC's primary IPv4 CIDR (e.g. any host in the VPC). Use when your jump host is not the Terraform bastion (missing the bastion security group); otherwise leave false and rely on bastion SG + allowed_ssh_cidr."
  type        = bool
  default     = false
}

variable "bastion_public_subnet_id" {
  description = "Public subnet ID (same vpc_id, route to Internet Gateway) for a jump host. Set null to skip bastion."
  type        = string
  default     = null
  nullable    = true
}

variable "bastion_allowed_ssh_cidr" {
  description = "CIDR blocks allowed to SSH to the bastion (e.g. your public IP /32). Required when bastion_public_subnet_id is set."
  type        = list(string)
  default     = null
  nullable    = true
}

variable "bastion_instance_type" {
  description = "Instance type for the mongosh jump host."
  type        = string
  default     = "t3.small"
}

variable "additional_security_group_name" {
  description = "Optional name of an existing security group in vpc_id to attach to MongoDB instances (e.g. shared SSH SG) alongside this module's SG."
  type        = string
  default     = null
  nullable    = true
}

variable "additional_security_group_ids" {
  description = "Optional extra security group IDs to attach (merged after the module SG and any additional_security_group_name lookup)."
  type        = list(string)
  default     = []
}

variable "mongodb_client_cidr" {
  description = "CIDR blocks that may connect to mongod (e.g. app tier private CIDR). Replica set also allows members on this SG."
  type        = list(string)
}

variable "instance_type" {
  description = "Must satisfy RAM/vCPU; default m7i.4xlarge is 64 GiB RAM, 16 vCPU (verify in target region)."
  type        = string
  default     = "m7i.4xlarge"
}

variable "data_volume_size_gb" {
  description = "MongoDB data volume size (GB); production goal here is 1 TB."
  type        = number
  default     = 1000
}

variable "data_volume_type" {
  description = "EBS volume type; gp3 is typical for MongoDB on SSD-backed storage."
  type        = string
  default     = "gp3"
}

variable "data_volume_iops" {
  description = "gp3 provisioned IOPS (3000–16000). Leave null for AWS default (3000) when using gp3."
  type        = number
  default     = null
  nullable    = true
}

variable "data_volume_throughput" {
  description = "gp3 throughput in MB/s (125–1000). Leave null for AWS default (125 MB/s) when using gp3."
  type        = number
  default     = null
  nullable    = true
}

variable "mongodb_version" {
  description = "Semantic target shown in yum repo name only. The dnf baseurl uses mongodb_major.0 (e.g. 8.0) per MongoDB Enterprise on Amazon Linux docs — not this field — so the mongodb-enterprise metapackage resolves."
  type        = string
  default     = "8.3"
}

variable "mongodb_major" {
  description = "Major version only; used for OS tuning (e.g. Transparent Huge Pages: MongoDB 8.0+ doc guidance differs from earlier)."
  type        = number
  default     = 8
}

variable "replica_set_name" {
  description = "replication.replSetName"
  type        = string
  default     = "rs0"
}

variable "mongodb_create_initial_root_user" {
  description = "When true, node 0 bootstrap creates a SCRAM user with role root on admin after rs.initiate (password from mongodb_initial_root_password or a random value stored in SSM)."
  type        = bool
  default     = true
}

variable "mongodb_initial_root_username" {
  description = "Username for the optional bootstrap root user (created in admin)."
  type        = string
  default     = "root_fss"
}

variable "mongodb_initial_root_password" {
  description = "Password for the bootstrap root user (stored in SSM and applied at node-0 bootstrap). Default root_fss for lab use. Set null explicitly for a random password (see terraform output / SSM)."
  type        = string
  default     = "root_fss"
  sensitive   = true
  nullable    = true
}

variable "mongodb_bootstrap_peer_stabilize_seconds" {
  description = "After all three members accept TCP 27017 and local mongod is stable, sleep this long before rs.initiate so peers are likely past WiredTiger recovery (Terraform does not wait for user_data on other nodes)."
  type        = number
  default     = 60

  validation {
    condition     = var.mongodb_bootstrap_peer_stabilize_seconds >= 0 && var.mongodb_bootstrap_peer_stabilize_seconds <= 600
    error_message = "Use 0–600 seconds."
  }
}

variable "member_instance_names" {
  description = "EC2 Name tag per replica member in subnet_ids order. If null, names are <replica_set_name>-mongodb-1..3."
  type        = list(string)
  default     = null
  nullable    = true

  validation {
    condition     = var.member_instance_names == null || length(var.member_instance_names) == 3
    error_message = "member_instance_names must be null or exactly three strings (one per member)."
  }
}

variable "key_name" {
  description = "Name of an existing AWS EC2 key pair to attach to instances. Ignored if ssh_public_key_file is set (use when the key pair is already created in the AWS console)."
  type        = string
  default     = null
}

variable "ssh_public_key_file" {
  description = "Path to your SSH public key file (e.g. .pub). Create it from your .pem: ssh-keygen -y -f mykey.pem > mykey.pub. If set, Terraform creates aws_key_pair and uses it for all MongoDB instances."
  type        = string
  default     = null
}

variable "ec2_key_pair_name" {
  description = "AWS key pair name when ssh_public_key_file is set; defaults to \"<replica_set_name>-ec2-key\"."
  type        = string
  default     = null
}

variable "extra_tags" {
  description = "Additional tags for all resources."
  type        = map(string)
  default     = {}
}

variable "root_volume_size_gb" {
  description = "Root volume size (GB); OS + logs; keep data on dedicated volume per MongoDB production notes."
  type        = number
  default     = 100
}

variable "mongod_bind_ip" {
  description = "net.bindIp for mongod.conf (use private IP list or 0.0.0.0 only with strict security groups — MongoDB production networking)."
  type        = string
  default     = "0.0.0.0"
}

variable "associate_public_ip_address" {
  description = "Assign a public IPv4 at launch (subnets must have a route to an Internet Gateway). Set allowed_ssh_cidr for SSH from your IP."
  type        = bool
  default     = false
}
