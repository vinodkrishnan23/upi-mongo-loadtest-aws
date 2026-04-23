variable "aws_region" {
  description = "AWS region for the k6 runner."
  type        = string
}

variable "vpc_id" {
  description = "VPC for the k6 runner."
  type        = string
}

variable "subnet_id" {
  description = "Subnet to place the k6 runner in (typically same VPC/AZ as MongoDB for low RTT)."
  type        = string
}

variable "allowed_ssh_cidr" {
  description = "CIDR blocks allowed to SSH to port 22 (e.g. [\"203.0.113.10/32\"]). Ignored when allowed_ssh_cidr_auto is true."
  type        = list(string)
  default     = []
}

variable "allowed_ssh_cidr_auto" {
  description = "If true, allow SSH only from the public IPv4 of the machine running Terraform (fetched from https://checkip.amazonaws.com at plan/apply). Requires outbound HTTPS from that machine. Overrides allowed_ssh_cidr."
  type        = bool
  default     = false
}

variable "associate_public_ip_address" {
  description = "Assign a public IPv4 at launch (subnet must be public)."
  type        = bool
  default     = true
}

variable "instance_type" {
  description = "k6 runner instance type. 64 vCPU (\"64 cores\") is commonly c7i.16xlarge."
  type        = string
  default     = "c7i.16xlarge"
}

variable "instance_name" {
  description = "EC2 Name tag."
  type        = string
  default     = "k6-runner"
}

variable "key_name" {
  description = "Existing EC2 key pair name (used when ssh_public_key_file is null)."
  type        = string
  default     = null
  nullable    = true
}

variable "ssh_public_key_file" {
  description = "Path to SSH public key file (.pub). When set, Terraform creates an EC2 key pair."
  type        = string
  default     = null
  nullable    = true
}

variable "ec2_key_pair_name" {
  description = "Key pair name to create when ssh_public_key_file is set."
  type        = string
  default     = null
  nullable    = true
}

variable "extra_tags" {
  description = "Extra tags applied via provider default_tags."
  type        = map(string)
  default     = {}
}

