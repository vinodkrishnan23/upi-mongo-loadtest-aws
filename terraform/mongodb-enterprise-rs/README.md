# MongoDB Enterprise replica set (AWS, Terraform)

**Secrets / tfvars:** Do not commit real `terraform.tfvars` or keys. Copy from `terraform.tfvars.example`, keep secrets in gitignored `*.auto.tfvars` or env/SSO — see the [repository root README](../../README.md).

Terraform configuration for a **3-node MongoDB Enterprise** replica set on EC2 (Amazon Linux 2023), one member per subnet/AZ in an **existing VPC**. Default **MongoDB Enterprise 8.3** with production-oriented OS tuning (THP, NUMA, WiredTiger readahead, SSM-backed **keyFile**, **authorization** enabled, automated **`rs.initiate`** on the first node).

## Prerequisites

- Terraform >= 1.5
- AWS credentials with rights for EC2, EBS, IAM, SSM Parameter Store, VPC
- One VPC and **three subnets in three different Availability Zones** (validated at plan time)
- Three free host addresses in each subnet CIDR (see `mongodb_private_ip_hostnum`, default `50`)
- Ability to reach `repo.mongodb.com` from instances (outbound HTTPS for `dnf`)
- EC2 uses the **standard Amazon Linux 2023** image from this module’s AMI filter (not **ECS-optimized** or **minimal**). If instances were created with an ECS-optimized AMI, user-data did not install MongoDB — fix the AMI in Terraform and **replace** the instances (see `lifecycle` `ignore_changes` on `ami` in `ec2.tf`).

### AWS authentication

Terraform uses the **AWS provider** credential chain. You can:

1. **Do nothing in tfvars** — rely on `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, and/or `AWS_PROFILE` / `AWS_REGION`, or `~/.aws/credentials` and `aws sso login`.
2. **Set keys in tfvars** — optional variables (see `terraform.tfvars.example`):
   - `aws_access_key_id`
   - `aws_secret_access_key` (sensitive)
   - `aws_session_token` (optional; for STS/assumed-role temporary creds)

3. **Gitignored file** — the [repository root `.gitignore`](../../.gitignore) ignores `*.auto.tfvars`. Put secrets in e.g. `aws.auto.tfvars`:

   ```hcl
   aws_access_key_id     = "AKIA..."
   aws_secret_access_key = "..."
   aws_session_token     = "..." # only if using temporary credentials
   ```

   Terraform loads `*.auto.tfvars` automatically alongside `terraform.tfvars`.

**Security:** Never commit long-lived access keys. Prefer IAM roles, SSO, or short-lived keys in ignored files.

### Resource tags (`extra_tags`)

Set **`extra_tags`** in `terraform.tfvars` (a `map(string)`). Values are **merged** with built-in tags via the AWS provider **`default_tags`** (`Project`, `ManagedBy`, etc.) and propagate to supported resources (EC2, EBS volumes, security groups, IAM role/instance profile where permitted, SSM parameters, key pairs). Keys with hyphens must be quoted in HCL, e.g. `"expire-on" = "2027-01-01"`.

### Extra security groups on instances

The stack always creates and attaches **`aws_security_group.mongodb`** (replica traffic + `mongodb_client_cidr` on 27017). Optionally attach more IDs:

- **`additional_security_group_ids`** — Additional SG **IDs** merged onto each MongoDB instance.
- **`additional_security_group_name`** — Optional lookup of one SG by **name** in `vpc_id` (same merge behavior).

### Bastion jump host (optional)

Place members in your chosen subnets (often **public** subnets for routing); keep **`associate_public_ip_address = false`** so they **only** get private IPs. Then set:

- **`bastion_public_subnet_id`** — One **public** subnet in the **same `vpc_id`** (must have a default route to an Internet Gateway for the bastion’s public IP).
- **`bastion_allowed_ssh_cidr`** — Your laptop’s public IPv4 as a `/32` (see `curl -4 ifconfig.me`).
- **`bastion_instance_type`** — Defaults to `t3.small`.

Terraform creates a small Amazon Linux 2023 instance with **`mongosh`** installed (MongoDB **community** repo — shell only; it connects to your **Enterprise** nodes on the standard port). The MongoDB security group allows **TCP 27017** and **TCP 22** from the bastion security group (`aws_security_group_rule`), so you can **`mongosh`** from the bastion and optionally **`ssh`** from the bastion to a member’s **private IP** for troubleshooting (same key as EC2).

Flow: **`ssh -i key.pem ec2-user@<bastion_public_ip>`** → **`mongosh`** using **`terraform output member_private_ips`** in a seed list, e.g. `mongosh "mongodb://<ip1>:27017,<ip2>:27017,<ip3>:27017/?replicaSet=<replica_set_name>"` (add users/credentials per `mongodb_authorization_note`). Bastion rules are **inline** on the MongoDB security group (separate `aws_security_group_rule` resources were removed — mixing them could drop port **22/27017** from the bastion on apply). SSH/mongosh from the bastion **must** originate from the **Terraform bastion** EC2 (that security group); if you use another jump host in the VPC, set **`mongodb_ssh_allowed_from_vpc = true`** or **`allowed_ssh_cidr`** to your VPC/jump CIDR. If **`mongosh`** reports **`ECONNREFUSED`**, **`mongod` is not listening** — check **`sudo systemctl status mongod`**, **`journalctl -u mongod`**, and **`/var/log/mongo-bootstrap.log`**.

If `bastion_public_subnet_id` is set, **`bastion_allowed_ssh_cidr` is required** (validated at plan time).

## Quick start

```bash
cd terraform/mongodb-enterprise-rs
cp terraform.tfvars.example terraform.tfvars
# Edit: aws_region, vpc_id, subnet_ids, mongodb_client_cidr, optional repo credentials

terraform init
terraform plan
terraform apply
```

After apply, use **`member_private_ips`** and **`replica_set_name`** for connections. Outputs **`bastion_public_ip`** / **`bastion_connection_hint`** appear when the bastion is enabled.

**Bastion:** set **`bastion_public_subnet_id`** and **`bastion_allowed_ssh_cidr`**, then SSH to the bastion and run **`mongosh`** there (see Bastion section above).

**SSH directly to a MongoDB node** (public subnet + public IP): set `associate_public_ip_address = true` and **`allowed_ssh_cidr`** — less common if you use a bastion only.

### SSH and your `.pem` file

AWS EC2 stores only the **public** half of an SSH key pair. Your **private `.pem`** stays on your laptop and is used by `ssh -i mykey.pem ec2-user@<ip>`.

**Option A — Let Terraform register your key (recommended if you have a `.pem` locally):**

```bash
ssh-keygen -y -f /path/to/your-key.pem > /path/to/your-key.pub
```

In `terraform.tfvars`:

```hcl
ssh_public_key_file = "/path/to/your-key.pub"
# ec2_key_pair_name = "my-custom-name"   # optional; default rs0-ec2-key
```

**Option B — Key pair already exists in the AWS console:** set `key_name = "that-key-pair-name"` and do **not** set `ssh_public_key_file`.

Output **`ec2_ssh_key_pair_name`** shows which key pair is attached.

## MongoDB version

| Variable            | Default   | Purpose                                              |
| ------------------- | --------- | ---------------------------------------------------- |
| `mongodb_version`   | **`8.3`** | Label only; Enterprise yum path is `.../mongodb-enterprise/<major>.0/...` per MongoDB (e.g. `8.0` for MongoDB 8.x on AL2023). |
| `mongodb_major`     | **8**     | OS tuning branch (THP enable vs disable, etc.)     |

Override only if you intentionally use another **8.x** or **7.x** line (adjust `mongodb_major` accordingly for THP behavior).

Optional Enterprise repo login (some subscriptions):

```hcl
mongodb_enterprise_repo_username = "your-user"
mongodb_enterprise_repo_password = "your-pass"
```

## What gets created

- Optional **bastion** EC2 in **`bastion_public_subnet_id`** ( **`associate_public_ip_address = true`** ) with **`mongosh`**, security group allowing SSH from **`bastion_allowed_ssh_cidr`**, and a rule on the MongoDB SG allowing **27017** from the bastion
- Three **m7i.4xlarge**-class instances (configurable), **static private IPs** via `cidrhost` per subnet, **no public IPv4** on members when **`associate_public_ip_address = false`**. Optional **`member_instance_names`** sets the EC2 **Name** tag (and data volume `Name` as `<name>-data`); default is `<replica_set_name>-mongodb-1` … `-3`.
- **1 TB gp3** encrypted data volume per node (AWS default **3000 IOPS** and **125 MB/s** unless you set `data_volume_iops` / `data_volume_throughput`), **XFS** on `/data/mongo/db`
- **random_password** → **SSM SecureString** for shared **keyFile**; IAM allows instances to read it
- **Security group**: inter-member `27017`, optional client CIDRs, optional SSH
- **IAM**: SSM Session Manager + SSM read for keyfile parameter
- **User-data**: installs **mongodb-enterprise**, merges **`/etc/mongod.conf`**, enables **authorization** + **keyFile**, THP/NUMA/GLIBC per current Production Notes; **node 0** runs **`mongo-rs-initiate`** after all members listen on `27017`

## Outputs

Important: **`member_private_ips`**, **`member_public_ips`**, **`replica_set_name`**, **`bastion_public_ip`** (if enabled), **`bastion_connection_hint`**, **`ssm_keyfile_parameter_name`**, **`thp_numa_notes`**, **`mongodb_authorization_note`**, **`mongodb_x509_cluster_auth_note`**.

## Operations

- **Rotate keyFile**: taint/recreate SSM parameter and instances (planned downtime) or follow MongoDB rotation docs
- **x.509 cluster auth**: not automated here; see output `mongodb_x509_cluster_auth_note`
- **Application users**: create SCRAM users after deployment; keyFile is for replica set member authentication

## References

- [MongoDB Production Notes](https://www.mongodb.com/docs/manual/administration/production-notes/)
- [TCMalloc / THP (MongoDB 8.x)](https://www.mongodb.com/docs/manual/administration/tcmalloc-performance/)
- [Install MongoDB Enterprise on Amazon Linux](https://www.mongodb.com/docs/manual/tutorial/install-mongodb-enterprise-on-amazon/)
- [Deploy a replica set](https://www.mongodb.com/docs/manual/tutorial/deploy-replica-set/)
