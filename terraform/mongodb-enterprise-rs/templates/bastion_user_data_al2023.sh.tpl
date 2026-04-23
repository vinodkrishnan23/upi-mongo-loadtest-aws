#!/bin/bash
# Amazon Linux 2023 — install mongosh (client only) for replica set access from this jump host.
set -euo pipefail
exec > >(tee /var/log/bastion-user-data.log | logger -t bastion-user-data -s 2>/dev/console) 2>&1

tee /etc/yum.repos.d/mongodb-org.repo >/dev/null <<EOF
[mongodb-org-mongosh]
name=MongoDB mongosh (${mongo_repo_series})
baseurl=https://repo.mongodb.org/yum/amazon/2023/mongodb-org/${mongo_repo_series}/x86_64/
gpgcheck=1
enabled=1
gpgkey=https://www.mongodb.org/static/pgp/server-${mongo_repo_series}.asc
EOF

dnf install -y mongodb-mongosh
mongosh --version
