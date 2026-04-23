# k6 runner (EC2) — standalone Terraform stack

**Secrets / tfvars:** Do not commit real `terraform.tfvars` or AWS keys. Copy from `terraform.tfvars.example` — see the [repository root README](../../README.md).

This stack provisions a **single EC2 host** in your VPC whose job is to **seed demo data** (Node) and **run k6** against an existing MongoDB replica set (for example the separate `terraform/mongodb-enterprise-rs` stack). It does **not** create MongoDB.

## What you will do (high level)

1. Configure AWS + VPC + subnet + SSH in `terraform.tfvars`.
2. Ensure **network path** from this instance to MongoDB on **27017** (security groups).
3. Run `terraform init` and `terraform apply`.
4. Wait for **first-boot bootstrap** (can take several minutes — it builds a custom `k6` with `xk6-mongo`).
5. SSH in as **`ec2-user`** (Amazon Linux 2023), confirm `k6` and `/home/ec2-user/demo/*`.
6. Set **`MONGO_URI`** to your cluster (not supplied by this stack), run **seed once**, then **`k6 run`**.

---

## What Terraform creates

| Resource | Purpose |
|----------|---------|
| `aws_instance.k6_runner` | Load generator (default `c7i.16xlarge`) |
| `aws_security_group.k6_runner` | SSH in from `allowed_ssh_cidr`; **all outbound** allowed |
| `aws_key_pair.managed` (optional) | Created when `ssh_public_key_file` is set |

Files on the instance (**no git** on the runner) come from **user data** at first boot:

- `demo/k6/payment-scenarios.js` → `/home/ec2-user/demo/payment-scenarios.js`
- `demo/seed/seed.mjs` → `/home/ec2-user/demo/seed.mjs`
- Runbook → `/home/ec2-user/demo/SEED_AND_RUN.txt`

Bootstrap log: **`/var/log/k6-runner-bootstrap.log`**

---

## Prerequisites

- **Terraform** `>= 1.5` and **AWS provider** `>= 5` (see `versions.tf`).
- **This repository** on the machine where you run Terraform (paths `../../demo/k6/...` and `../../demo/seed/...` must exist relative to this module).
- **VPC / subnet** with a route to the internet (IGW or NAT) so the instance can `dnf install` and download Go modules for the `k6` build.
- **SSH access**: either an existing EC2 key pair name (`key_name`) or `ssh_public_key_file` so Terraform can create a key pair.
- **MongoDB reachable from the runner’s subnet** on **TCP 27017**.  
  This stack only opens the runner’s **outbound** side. You must attach or update rules on the **MongoDB** security group (or NACLs) so traffic from the runner (or its subnet / the runner security group) is allowed. If the runner has no public IP, use a **private** subnet that can reach MongoDB and connect via bastion or VPN.

### AWS credentials (same pattern as `terraform/mongodb-enterprise-rs`)

1. **Recommended:** gitignored `*.auto.tfvars` next to this stack, for example `aws.auto.tfvars`:

   ```hcl
   aws_access_key_id     = "AKIA..."
   aws_secret_access_key = "..."
   aws_session_token     = null # or set for STS session keys
   ```

2. Or set the same variables in `terraform.tfvars` (do not commit secrets).

3. Or leave `aws_access_key_id` / `aws_secret_access_key` / `aws_session_token` unset and use **environment variables**, **`AWS_PROFILE`**, or **SSO** (`aws sso login`).

If `terraform plan` reports **no valid credential sources**, none of the above is configured for Terraform.

---

## Step 1 — Configure variables

```bash
cd terraform/k6-runner
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars` and set at least:

| Variable | Notes |
|----------|--------|
| `aws_region` | Region where the runner is launched |
| `vpc_id` | VPC that contains MongoDB (or a VPC peered / connected to it) |
| `subnet_id` | Subnet for the ENI; use a **public** subnet if `associate_public_ip_address = true` |
| SSH who can reach port **22** | **Either** `allowed_ssh_cidr_auto = true` (allow the **public IPv4 of the laptop/CI** that runs Terraform; needs HTTPS to `checkip.amazonaws.com`) **or** `allowed_ssh_cidr_auto = false` and `allowed_ssh_cidr = ["YOUR.PUBLIC.IP/32"]` |
| SSH key | **Either** `ssh_public_key_file = "~/.ssh/id_rsa.pub"` **or** `key_name = "your-existing-keypair"` |

Optional: `instance_type`, `associate_public_ip_address`, `instance_name`, `extra_tags`.

---

## Step 2 — Deploy

```bash
cd terraform/k6-runner
terraform init
terraform plan
terraform apply
```

Useful outputs after apply:

```bash
terraform output ssh_hint
terraform output -raw public_ip
terraform output -raw private_ip
terraform output runner_paths
```

---

## Step 3 — Wait for bootstrap

On first boot, cloud-init runs a script that:

1. Writes `/home/ec2-user/demo/*` (so the runbook exists even if later steps fail).
2. Installs packages (Node, Go, `mongosh`, …).
3. Builds **`/usr/local/bin/k6`** with **`xk6-mongo`** (can take **many minutes**).

Watch progress (SSH in first, or use SSM if you add it):

```bash
sudo tail -f /var/log/k6-runner-bootstrap.log
```

When finished you should see a line like **`k6 runner bootstrap complete`** and **`k6 version`** output from the build step.

---

## Step 4 — SSH and verify

Use **`ec2-user`** (Amazon Linux 2023), not `ubuntu`:

```bash
ssh -i /path/to/your-key.pem ec2-user@$(terraform output -raw public_ip)
```

On the instance:

```bash
k6 version
ls -la /home/ec2-user/demo/
cat /home/ec2-user/demo/SEED_AND_RUN.txt
```

If `k6` is missing but the demo directory exists, open the bootstrap log and fix or re-run the **`xk6 build`** line (see **Troubleshooting**).

---

## Step 5 — Build `MONGO_URI`

This stack **does not** read your MongoDB Terraform state and **does not** embed credentials. You export a normal **MongoDB connection URI** when you run seed and k6.

Requirements for the demo scripts:

- Replica set in the URI: **`replicaSet=<your_rs_name>`**
- **`w=majority`** (needed for transactions in the k6 script)
- Database path **`/fss_demo`** for the seed script (same DB the k6 script uses)

Example shape:

```text
mongodb://USER:PASSWORD@host1:27017,host2:27017,host3:27017/fss_demo?authSource=admin&replicaSet=rs0&w=majority
```

**If you use `terraform/mongodb-enterprise-rs`:**

- From that directory: `terraform output member_private_ips` (or public IPs if that is how you connect).
- Credentials: follow that module’s README / outputs, e.g. `terraform output -raw mongosh_initial_root_uri` (sensitive) or the SSM password parameter it documents. The `mongosh_initial_root_uri` output is formatted for the **`mongosh`** CLI; adapt the same hosts, user, password, `authSource`, and `replicaSet` into a **driver-style** URI with **`/fss_demo`** and **`w=majority`** for `MONGO_URI`.
- URL-encode special characters in the password when placing it in the URI.

Ensure the **MongoDB security group** allows this runner’s **private IP** (or its whole subnet / the runner SG) on **27017**.

---

## Step 6 — Seed (once per database)

```bash
export MONGO_URI='mongodb://.../fss_demo?authSource=admin&replicaSet=...&w=majority'
node /home/ec2-user/demo/seed.mjs
```

Creates database **`fss_demo`**, collections **`accounts`** and **`payments`**, and **100,000** demo accounts (`user_0@upi` … `user_99999@upi`).

---

## Step 7 — Run load

```bash
export MONGO_URI='mongodb://.../fss_demo?authSource=admin&replicaSet=...&w=majority'
k6 run /home/ec2-user/demo/payment-scenarios.js
```

Tune scenarios inside `payment-scenarios.js` in the repo, then re-apply so a **new** instance picks up the embedded file (see below).

---

## Updating scripts or bootstrap

Embedded files and the bootstrap script are part of **`user_data`**. This module sets **`user_data_replace_on_change = true`**, so when you change `templates/user_data_al2023.sh.tpl` or the embedded `demo/k6` / `demo/seed` files and run **`terraform apply`**, Terraform should **replace** the EC2 instance and cloud-init will run again.

If you ever need to force a rebuild without a user-data diff:

```bash
terraform apply -replace='aws_instance.k6_runner'
```

After replacement, **IP addresses may change** — use `terraform output` again for SSH.

---

## Troubleshooting

| Symptom | What to check |
|---------|----------------|
| `SEED_AND_RUN.txt` or `demo/` missing | Bootstrap exited before writing files, or user data never ran. Check **`/var/log/cloud-init-output.log`** and **`/var/log/k6-runner-bootstrap.log`**. |
| `k6` not found or old error about **`xk6`** / **`missing flag; k6 version already set`** | Older bootstrap used **`-o`**; current template uses **`--output`**. Recreate the instance from an up-to-date repo or run the **`xk6 build ... --output /usr/local/bin/k6`** command manually as root (see template). |
| Seed: **`Cannot find package 'mongodb'`** | The seed script needs **`npm install`** in `/home/ec2-user/demo`. New bootstraps embed **`package.json`** and run **`npm install --omit=dev`** automatically. On an older runner: `cd /home/ec2-user/demo`, copy `demo/seed/package.json` from the repo (or paste the same JSON), then **`npm install --omit=dev`**. |
| Seed / k6: auth or timeout | Wrong **`MONGO_URI`**, SG not allowing **27017** from runner, or wrong `replicaSet` / `authSource`. |
| `terraform plan` shows no instance replace after editing scripts | Confirm `user_data_replace_on_change` is **true** in `main.tf` and that you saved the repo files Terraform reads; use **`-replace=`** if needed. |
| SSH timeout | Wrong IP after replace; `allowed_ssh_cidr` does not include your IP; instance in private subnet without bastion. |

---

## Teardown

```bash
cd terraform/k6-runner
terraform destroy
```

---

## Notes

- **OS:** Amazon Linux 2023; login user **`ec2-user`**.
- The runner is intentionally minimal: load generation only. Metrics dashboards belong in a **separate** stack if you add them later.
