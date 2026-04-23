# 30K-TPS / FSS Mongo payment demo

End-to-end: **Terraform** provisions a **3-node MongoDB Enterprise** replica set on EC2 and an optional **k6 runner**; you **seed** data and run **k6** (xk6-mongo) against MongoDB. Optional **Docker** stack in `demo/` adds InfluxDB + Grafana for charts.

**Stack-specific details** (variables, bastion, tuning):

| Area | README |
|------|--------|
| **MongoDB on AWS** | [`terraform/mongodb-enterprise-rs/README.md`](terraform/mongodb-enterprise-rs/README.md) |
| **k6 runner EC2** | [`terraform/k6-runner/README.md`](terraform/k6-runner/README.md) |
| **Demo** (k6 JS, 100k seed, Docker metrics) | [`demo/README.md`](demo/README.md) |

---

## Prerequisites

- **AWS account**, IAM user or role able to create EC2, EBS, VPC rules, IAM, SSM.
- **VPC** with **three subnets in three different AZs** (MongoDB module requirement).
- **Terraform ≥ 1.5**, **AWS CLI** (optional, for SSO), **SSH client**.
- **MongoDB Enterprise** subscription / repo access if your AMI install requires it (see Mongo README).
- **This repo** cloned locally.

---

## Security, git, and tfvars (do this before `apply`)

1. **Never commit secrets.** The repo [`.gitignore`](.gitignore) ignores `*.tfvars`, `*.auto.tfvars`, `*.tfstate`, `.terraform/`, `.env`, private keys, etc. Always run **`git status`** before committing.

2. **Create local tfvars** from the examples (files are gitignored after copy):

   ```bash
   cp terraform/mongodb-enterprise-rs/terraform.tfvars.example terraform/mongodb-enterprise-rs/terraform.tfvars
   cp terraform/k6-runner/terraform.tfvars.example terraform/k6-runner/terraform.tfvars
   ```

3. **Edit** each `terraform.tfvars` (VPC IDs, subnets, regions, SSH, Mongo client CIDRs, etc.). See the stack READMEs for every variable.

4. **AWS credentials** — either leave `aws_access_key_id` / `aws_secret_access_key` unset and use **`AWS_PROFILE`**, **`aws sso login`**, or environment variables — or put static keys in a **gitignored** `aws.auto.tfvars` next to the stack (same HCL keys as in the examples).

5. If **`terraform.tfvars` was ever committed**, run **`git rm --cached …/terraform.tfvars`** and **rotate** any exposed secrets.

6. After edits: **`terraform plan`** → review → **`terraform apply`**.

---

## Step-by-step: get the demo running

### Step 1 — Deploy MongoDB (`terraform/mongodb-enterprise-rs`)

```bash
cd terraform/mongodb-enterprise-rs
terraform init
terraform plan
terraform apply
```

**What Terraform does (normal case):** user-data installs **mongod**, configures **keyFile** + **authorization**, and on **node 0** runs a bootstrap script that waits for peers, runs **`rs.initiate`**, waits for a primary, and (if enabled) creates the **initial root SCRAM user**.

**Recommended tfvars for a smooth app path:** set **`mongodb_create_initial_root_user = true`** (default in many setups) so you do **not** need manual `rs.initiate` / `createUser`. Pick a strong password or use **`mongodb_initial_root_password = null`** for a random password stored in SSM (see Mongo README outputs).

**After apply:**

```bash
terraform output member_private_ips
terraform output replica_set_name
terraform output mongosh_after_apply_summary   # non-sensitive hints
# If bootstrap user is enabled:
terraform output -raw mongosh_initial_root_uri   # sensitive; includes password
```

**Verify on a member or bastion** (if something fails): see Mongo README — `sudo systemctl status mongod`, `sudo tail -200 /var/log/mongo-bootstrap.log`, `journalctl -u mongod -b`.

---

### Step 2 — Manual MongoDB steps **only if** bootstrap did not finish

Use this when **replica set never formed**, **no primary**, or you **turned off** automatic root user creation and need a lab user manually.

1. **Connect with `mongosh`** to a member (bastion, VPN, or jump host) using the **private** seed list from **`terraform output member_private_ips`** — format: `10.0.x.x:27017` comma-separated (see [`check`](check) for the idea).

2. **Replace** the example IPs in [`check`](check) lines 7–23 with **your** three member IPs and **`_id`** with your **`replica_set_name`** (default is often `rs0` — must match `replica_set_name` in tfvars).

3. Run **`rs.initiate({ ... })`** once from a shell that can reach all members, then **`rs.status()`** until a **PRIMARY** exists.

4. **`use admin`** then **`db.createUser({...})`** only if you **did not** use Terraform’s bootstrap user — use a **strong password** in production; the `check` snippet uses a **lab-only** example.

If Terraform bootstrap **already** ran `rs.initiate` and created the user, **do not** repeat `rs.initiate` (Mongo will error) and **do not** recreate the same user.

---

### Step 3 — Network: k6 runner → MongoDB

The k6 runner must reach **every** member on **TCP 27017**.

- In **`terraform/k6-runner`**, place the runner in a **subnet and security group** that can route to the MongoDB private IPs (same VPC, peering, or TGW as documented in your design).
- On the **MongoDB security group**, allow **27017** from the **k6 runner’s security group** (or runner subnet CIDR), in addition to any **`mongodb_client_cidr`** you already set.

See [`terraform/k6-runner/README.md`](terraform/k6-runner/README.md) (networking section).

---

### Step 4 — Deploy the k6 runner (`terraform/k6-runner`)

```bash
cd terraform/k6-runner
terraform init
terraform plan
terraform apply
```

Wait for **first-boot** user-data (custom **k6** build can take many minutes). Then **SSH** as **`ec2-user`** using **`terraform output ssh_hint`** / **`public_ip`**.

Details: [k6-runner README](terraform/k6-runner/README.md).

---

### Step 5 — Seed data and run the load test (on the runner)

From the runner (paths are where user-data installs scripts):

```bash
export MONGO_URI='mongodb://USER:PASSWORD@HOST1:27017,HOST2:27017,HOST3:27017/fss_demo?authSource=admin&replicaSet=RSNAME&w=majority'
cd /home/ec2-user/demo
node seed.mjs    # 100k accounts; see demo/seed/seed.mjs
k6 run payment-scenarios.js
```

Build **`MONGO_URI`** from your Mongo outputs (hosts, **`replica_set_name`**, user/password, URL-encoded password if needed). **`POOL`** in `demo/k6/payment-scenarios.js` must match seeded account count (**100_000** with current seed).

---

### Step 6 — Optional: local metrics (Influx + Grafana)

From your laptop (Mongo must be reachable from Docker if you point k6 there):

```bash
cd demo
docker compose up -d
```

Follow [`demo/README.md`](demo/README.md) for **`MONGO_URI`**, **`K6_OUT`**, and Grafana import.

---

## Repo layout

```text
README.md                     # This file — end-to-end path
check                         # mongosh snippets for manual RS init (do not run with bash; paste into mongosh)
demo/                         # k6 script, seed, optional Docker stack
terraform/mongodb-enterprise-rs/
terraform/k6-runner/
```

---

## Lock files

Run **`terraform init`** in each stack directory and **commit** the generated **`.terraform.lock.hcl`** so provider versions are pinned. It is **not** gitignored.
