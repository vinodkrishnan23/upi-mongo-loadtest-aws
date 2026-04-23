variable "ssm_parameter_prefix" {
  description = "Prefix for SSM parameters (keyFile path becomes {prefix}/{replica_set_name}/keyFile)."
  type        = string
  default     = "/mongodb/enterprise"
}

variable "mongodb_enterprise_repo_username" {
  description = "Optional MongoDB Enterprise repo username (https://www.mongodb.com/docs/manual/tutorial/install-mongodb-enterprise-on-amazon/). Leave empty if your subscription allows unauthenticated yum access to repo.mongodb.com."
  type        = string
  default     = ""
  sensitive   = true
}

variable "mongodb_enterprise_repo_password" {
  description = "Optional Enterprise repo password (paired with username when required)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "mongodb_private_ip_hostnum" {
  description = "Host index in each subnet CIDR (see terraform cidrhost); must be unused in all three subnets. Same index used in each subnet for stable member addresses."
  type        = number
  default     = 50

  validation {
    condition     = var.mongodb_private_ip_hostnum >= 4 && var.mongodb_private_ip_hostnum <= 251
    error_message = "Pick a host number between 4 and 251 that does not conflict with DHCP reservations or other endpoints in each subnet."
  }
}

variable "mongod_numa_interleave" {
  description = "When true, start mongod via numactl --interleave=all per MongoDB NUMA production notes (recommended on NUMA hosts; typically harmless on single-socket EC2)."
  type        = bool
  default     = true
}
