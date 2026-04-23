#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/k6-runner-bootstrap.log) 2>&1

# Drop scripts + runbook FIRST. If xk6/k6 build fails later, you still have seed + k6 JS and instructions.
install -d -m 0755 /home/ec2-user/demo
echo '${k6_script_b64}' | base64 -d >/home/ec2-user/demo/payment-scenarios.js
echo '${seed_script_b64}' | base64 -d >/home/ec2-user/demo/seed.mjs
echo '${seed_package_json_b64}' | base64 -d >/home/ec2-user/demo/package.json
chown ec2-user:ec2-user /home/ec2-user/demo/payment-scenarios.js /home/ec2-user/demo/seed.mjs /home/ec2-user/demo/package.json

cat >/home/ec2-user/demo/SEED_AND_RUN.txt <<'TXT'
Seed (once):

  export MONGO_URI='mongodb://USER:PASS@host1:27017,host2:27017,host3:27017/fss_demo?authSource=admin&replicaSet=rs0&w=majority'
  node /home/ec2-user/demo/seed.mjs

Run load:

  export MONGO_URI='mongodb://USER:PASS@host1:27017,host2:27017,host3:27017/fss_demo?authSource=admin&replicaSet=rs0&w=majority'
  k6 run /home/ec2-user/demo/payment-scenarios.js

If seed says Cannot find package 'mongodb': run once:
  cd /home/ec2-user/demo && npm install --omit=dev

Logs:
- bootstrap: /var/log/k6-runner-bootstrap.log
TXT
chown ec2-user:ec2-user /home/ec2-user/demo/SEED_AND_RUN.txt

# Build + runtime prerequisites.
dnf install -y git golang ca-certificates make gcc jq awscli tar gzip nodejs npm || \
  yum install -y git golang ca-certificates make gcc jq aws-cli tar gzip nodejs npm || true

# mongosh for connectivity checks/debug (optional for k6 itself).
cat >/etc/yum.repos.d/mongodb-org.repo <<'REPO'
[mongodb-org-8.0]
name=MongoDB Repository
baseurl=https://repo.mongodb.org/yum/amazon/2023/mongodb-org/8.0/x86_64/
gpgcheck=1
enabled=1
gpgkey=https://pgp.mongodb.com/server-8.0.asc
REPO
dnf clean all || true
dnf install -y mongodb-mongosh || true

# Node driver for seed.mjs (import 'mongodb')
cd /home/ec2-user/demo
sudo -u ec2-user npm install --omit=dev

# Build a k6 binary with MongoDB support (transactions, updateOne) via xk6-mongo.
export HOME=/root
export GOPATH=/root/go
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$${GOPATH}/bin"

go install go.k6.io/xk6/cmd/xk6@v0.13.4
mkdir -p /opt/k6
cd /opt/k6
# xk6 only accepts --output (not -o); unknown flags are parsed as a second k6 version and fail.
if ! /root/go/bin/xk6 build v0.55.0 --with github.com/GhMartingit/xk6-mongo --output /usr/local/bin/k6; then
  echo "ERROR: xk6 build failed — see log above. Scripts are under /home/ec2-user/demo/ ; fix deps and re-run build manually."
  exit 1
fi

echo "k6 runner bootstrap complete"
