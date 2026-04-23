#!/bin/bash
# Amazon Linux 2023 bootstrap for MongoDB Enterprise replica set members.
# - Production Notes: https://www.mongodb.com/docs/manual/administration/production-notes/
# - MongoDB 8.x THP + TCMalloc: https://www.mongodb.com/docs/manual/administration/tcmalloc-performance/
set -euo pipefail
exec > >(tee /var/log/mongo-bootstrap.log) 2>&1

export AWS_REGION="${aws_region}"
export AWS_DEFAULT_REGION="${aws_region}"

MONGO_MAJOR=${mongo_major}
DATA_DEV="${data_device}"
MOUNT="${mongo_dbpath}"
NODE_INDEX="${node_index}"
SSM_NAME="${ssm_keyfile_parameter}"
REPO_USER="${repo_username}"
REPO_PASS="${repo_password}"

# --- sysctl (production notes) ---
cat >/etc/sysctl.d/99-mongodb.conf <<'SYSCTL'
vm.swappiness = 1
vm.zone_reclaim_mode = 0
net.ipv4.tcp_fin_timeout = 30
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 16384
SYSCTL
sysctl --system

# --- MongoDB 8.x: enable THP before mongod (TCMalloc doc systemd unit) ---
if [[ "$MONGO_MAJOR" -ge 8 ]]; then
  cat >/etc/systemd/system/enable-transparent-huge-pages.service <<'THPUNIT'
[Unit]
Description=Enable Transparent Hugepages (THP) — MongoDB 8.x / TCMalloc
DefaultDependencies=no
After=sysinit.target local-fs.target
Before=mongod.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo always | tee /sys/kernel/mm/transparent_hugepage/enabled > /dev/null && echo defer+madvise | tee /sys/kernel/mm/transparent_hugepage/defrag > /dev/null && echo 0 | tee /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none > /dev/null && echo 1 | tee /proc/sys/vm/overcommit_memory > /dev/null'

[Install]
WantedBy=basic.target
THPUNIT
  systemctl daemon-reload
  systemctl enable --now enable-transparent-huge-pages.service
else
  cat >/etc/systemd/system/disable-thp.service <<'DISUNIT'
[Unit]
Description=Disable Transparent Huge Pages (MongoDB 7.x and earlier)
DefaultDependencies=no
After=sysinit.target local-fs.target
Before=mongod.service

[Service]
Type=oneshot
ExecStart=/bin/bash -c 'echo never | tee /sys/kernel/mm/transparent_hugepage/enabled || true'
RemainAfterExit=yes

[Install]
WantedBy=basic.target
DISUNIT
  systemctl daemon-reload
  systemctl enable --now disable-thp.service
fi

# --- chrony (NTP — production notes), tools ---
# Do not install package "curl" — AL2023 has curl-minimal; full curl conflicts with curl-minimal (dnf error).
dnf install -y chrony xfsprogs awscli numactl jq || yum install -y chrony xfsprogs aws-cli numactl jq
systemctl enable --now chronyd

mkdir -p /etc/systemd/system/mongod.service.d
cat >/etc/systemd/system/mongod.service.d/limits.conf <<'LIM'
[Service]
LimitNOFILE=64000
LimitNPROC=64000
LIM

# --- GLIBC_TUNABLES (TCMalloc per-CPU caches, MongoDB 8.x doc) ---
cat >/etc/systemd/system/mongod.service.d/tcmalloc-glibc.conf <<'GLIBC'
[Service]
Environment=GLIBC_TUNABLES=glibc.pthread.rseq=0
GLIBC

%{ if numa_interleave ~}
cat >/etc/systemd/system/mongod.service.d/numa.conf <<'NUMAOVR'
[Service]
ExecStart=
ExecStart=/usr/bin/numactl --interleave=all /usr/bin/mongod -f /etc/mongod.conf
NUMAOVR
%{ else ~}
cat >/etc/systemd/system/mongod.service.d/exec.conf <<'EXECCLR'
[Service]
ExecStart=
ExecStart=/usr/bin/mongod -f /etc/mongod.conf
EXECCLR
%{ endif ~}

# --- Data volume: XFS + WiredTiger readahead recommendation (8–32) ---
for _t in $(seq 1 30); do
  if [[ -b "$${DATA_DEV}" ]]; then break; fi
  sleep 2
done
if ! [[ -b "$${DATA_DEV}" ]]; then
  echo "Block device $${DATA_DEV} missing"; lsblk; exit 1
fi
if ! blkid "$${DATA_DEV}"; then
  mkfs.xfs -f "$${DATA_DEV}"
fi
mkdir -p "$${MOUNT}"
grep -q "$${DATA_DEV}" /etc/fstab || echo "$${DATA_DEV} $${MOUNT} xfs defaults,noatime,nodiratime 0 0" >>/etc/fstab
mount -a
mkdir -p "$${MOUNT}/db"

REAL_DEV="$(readlink -f "$${DATA_DEV}")"
blockdev --setra 16 "$${REAL_DEV}" || true

# --- MongoDB Enterprise yum (Amazon Linux 2023 x86_64) ---
# baseurl must use MongoDB's yum *line* (8.0 for 8.x, 7.0 for 7.x). ${mongodb_version} (e.g. 8.3) is not a valid repo path for the metapackage.
cat >/etc/yum.repos.d/mongodb-enterprise.repo <<REPO
[mongodb-enterprise-${mongodb_enterprise_yum_line}]
name=MongoDB Enterprise (yum ${mongodb_enterprise_yum_line}, target ${mongodb_version})
baseurl=https://repo.mongodb.com/yum/amazon/2023/mongodb-enterprise/${mongodb_enterprise_yum_line}/x86_64/
gpgcheck=1
enabled=1
gpgkey=https://pgp.mongodb.com/server-${mongo_major}.0.asc
repo_gpgcheck=1
REPO
%{ if repo_username != "" && repo_password != "" ~}
echo "username=$REPO_USER" >>/etc/yum.repos.d/mongodb-enterprise.repo
echo "password=$REPO_PASS" >>/etc/yum.repos.d/mongodb-enterprise.repo
%{ endif ~}

dnf clean all
# If mongo meta-package pulls full curl, allow replacing curl-minimal (AL2023 default).
dnf install -y --allowerasing mongodb-enterprise

mkdir -p /var/log/mongodb
chown -R mongod:mongod /var/log/mongodb "$${MOUNT}/db"

# --- keyFile from SSM (after mongod user exists) ---
aws ssm get-parameter --name "$SSM_NAME" --with-decryption --query Parameter.Value --output text >/etc/mongodb-keyfile
chmod 400 /etc/mongodb-keyfile
chown mongod:mongod /etc/mongodb-keyfile

# --- /etc/mongod.conf (snapshot merged to final) ---
cat >/etc/mongod.conf.snapshot <<'MGOC'
storage:
  dbPath: DBPATH_PLACEHOLDER
  wiredTiger:
    engineConfig:
      cacheSizeGB: WT_CACHE_GB
systemLog:
  destination: file
  path: /var/log/mongodb/mongod.log
  logAppend: true
net:
  bindIp: BIND_IP_PLACEHOLDER
  port: 27017
replication:
  replSetName: REPLNAME_PLACEHOLDER
processManagement:
  fork: false
security:
  authorization: enabled
  keyFile: /etc/mongodb-keyfile
MGOC

sed -i "s|DBPATH_PLACEHOLDER|$${MOUNT}/db|g" /etc/mongod.conf.snapshot
sed -i "s|WT_CACHE_GB|${wiredtiger_cache_gb}|g" /etc/mongod.conf.snapshot
sed -i "s|BIND_IP_PLACEHOLDER|${mongod_bind_ip}|g" /etc/mongod.conf.snapshot
sed -i "s|REPLNAME_PLACEHOLDER|${replica_set_name}|g" /etc/mongod.conf.snapshot
cp -f /etc/mongod.conf.snapshot /etc/mongod.conf

systemctl daemon-reload
systemctl enable mongod
systemctl start mongod

%{ if is_init_node ~}
cat >/usr/local/bin/mongo-rs-initiate.sh <<ENDINIT
#!/bin/bash
set -euo pipefail
exec >>/var/log/mongo-rs-initiate.log 2>&1

export AWS_DEFAULT_REGION="${aws_region}"
export AWS_REGION="${aws_region}"

MONGOSH=(/usr/bin/mongosh --host 127.0.0.1 --port 27017)

log_step() { echo "=== $$(date -Is) $$1 ==="; }

local_ping_ok() {
  "$${MONGOSH[@]}" --quiet --eval 'db.adminCommand({ ping: 1 }).ok' 2>/dev/null | grep -qx 1
}

# STEP 1 — this node: mongod must answer ping several times (avoids one-off flukes).
wait_local_mongod_stable() {
  log_step "STEP 1: wait for local mongod (127.0.0.1) — consecutive pings"
  local n=0
  until local_ping_ok && sleep 2 && local_ping_ok && sleep 2 && local_ping_ok; do
    n=$$((n+1))
    if [[ "$$n" -gt 180 ]]; then
      echo "Timeout waiting for stable local mongod ping"
      exit 1
    fi
    sleep 2
  done
}

# STEP 2 — every replica IP: TCP 27017 open three times in a row (Terraform cannot wait for other instances' user_data).
peer_tcp_once() {
  local H="$$1"
  timeout 4 bash -c "</dev/tcp/$${H}/27017" 2>/dev/null
}

wait_peer_tcp_stable() {
  local H="$$1"
  log_step "STEP 2: wait for peer $${H}:27017 (TCP open x3)"
  local n=0
  until peer_tcp_once "$$H" && sleep 2 && peer_tcp_once "$$H" && sleep 2 && peer_tcp_once "$$H"; do
    n=$$((n+1))
    if [[ "$$n" -gt 240 ]]; then
      echo "Timeout waiting for stable TCP on $${H}:27017"
      exit 1
    fi
    sleep 3
  done
}

wait_local_mongod_stable

for H in "${mongo_member_0}" "${mongo_member_1}" "${mongo_member_2}"; do
  wait_peer_tcp_stable "$$H"
done

log_step "STEP 2b: settle sleep (${mongodb_bootstrap_peer_stabilize_seconds}s) so peers are likely past WiredTiger startup"
sleep ${mongodb_bootstrap_peer_stabilize_seconds}

log_step "STEP 3: rs.initiate via local mongosh (all members should be listening)"
# Prefer explicit initiate; rs.status() alone can throw before initiation in ways that skip initiate in some shells.
"$${MONGOSH[@]}" --quiet --eval '
  try {
    if (rs.status().ok) { quit(0); }
  } catch (e) {}
  rs.initiate({
    _id: "${replica_set_name}",
    members: [
      { _id: 0, host: "${mongo_member_0}:27017" },
      { _id: 1, host: "${mongo_member_1}:27017" },
      { _id: 2, host: "${mongo_member_2}:27017" }
    ]
  });
'

log_step "STEP 4: wait until this node reports a writable primary (post-election)"
for _i in $$(seq 1 120); do
  if "$${MONGOSH[@]}" --quiet --eval 'try { db.adminCommand({ hello: 1 }).isWritablePrimary } catch (e) { false }' 2>/dev/null | grep -qx true; then
    break
  fi
  if [[ "$${_i}" -eq 120 ]]; then
    echo "Timeout waiting for isWritablePrimary after rs.initiate"
    exit 1
  fi
  sleep 3
done

%{ if mongodb_create_initial_root_user ~}
log_step "STEP 5: create initial root user (password from SSM; must match Terraform)"
ROOT_PASS="$$(aws ssm get-parameter --name "${ssm_initial_root_password_parameter}" --with-decryption --query Parameter.Value --output text)"
umask 077
cat >/tmp/mongo-create-root.js <<MONGOROOT
const u = $$(printf '%s' '${mongodb_initial_root_username}' | jq -Rs .);
const p = $$(printf '%s' "$${ROOT_PASS}" | jq -Rs .);
const adb = db.getSiblingDB('admin');
try {
  adb.createUser({ user: u, pwd: p, roles: [{ role: 'root', db: 'admin' }] });
} catch (e) {
  const m = String(e.message || e);
  if (m.includes('already exists')) { quit(0); }
  throw e;
}
MONGOROOT
"$${MONGOSH[@]}" /tmp/mongo-create-root.js
rm -f /tmp/mongo-create-root.js
%{ endif ~}
ENDINIT
chmod +x /usr/local/bin/mongo-rs-initiate.sh

cat >/etc/systemd/system/mongo-rs-initiate.service <<RSUNIT
[Unit]
Description=One-shot MongoDB replica set bootstrap (rs.initiate + optional root user)
After=mongod.service network-online.target
Wants=network-online.target
Requires=mongod.service

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=HOME=/root
Environment=AWS_DEFAULT_REGION=${aws_region}
Environment=AWS_REGION=${aws_region}
ExecStart=/usr/local/bin/mongo-rs-initiate.sh

[Install]
WantedBy=multi-user.target
RSUNIT
systemctl daemon-reload
systemctl enable --now mongo-rs-initiate.service
%{ endif ~}

touch /var/lib/cloud/instance/mongodb-bootstrap.ok
echo "Bootstrap complete for node index $${NODE_INDEX}"
