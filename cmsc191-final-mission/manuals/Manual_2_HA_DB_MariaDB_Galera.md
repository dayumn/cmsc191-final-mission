# Manual 2 — High-Availability Database (HA-DB) Installation & Configuration Manual
## 3-Node MariaDB 11.8.8 Galera Cluster, Local HAProxy Routing & Off-Node Disaster Recovery on Fedora Server 44

| Document Metadata | Value |
| :--- | :--- |
| **Document ID** | `CMSC191-FM-MAN2-HADB` |
| **Course / Institution** | CMSC 191 — Institute of Computer Science, UP Los Baños |
| **Author / Role** | Justin Dayne Bryant L. Pena (`jlpena1`) — Vice President for DevOps |
| **Target Rubric Scope** | Core HA-DB (40%) + **Bonus B** Advanced HA-DB Manual (+10%) + **Bonus C** Implementation (+10%) + **Bonus A** Automation (+5%) |
| **Database Engine** | MariaDB 11.8.8 + MariaDB Galera 26.4.27 (InnoDB, `READ-COMMITTED`, `ROW` binlog) |
| **Routing & Probe Layer** | Local HAProxy 3.0.31 per web node (`127.0.0.1:3306`) + Galera-Aware HTTP Probe (`:9200`) |
| **Operating System** | Fedora Server 44 (Kernel `7.2.5-200.fc44`, SELinux `Enforcing`) |
| **Companion Document** | [Manual 1 — High-Availability Web Service (HA-Web) Installation Manual](Manual_1_HA_Web_Drupal.md) |

---

## Table of Contents

1. [Overview and Objectives of the Database Deployment](#1-overview-and-objectives-of-the-database-deployment)
2. [Database Architecture and Design Rationale (Bonus B)](#2-database-architecture-and-design-rationale-bonus-b)
3. [Virtual Machine Specifications](#3-virtual-machine-specifications)
4. [Network Topology and IP Addressing](#4-network-topology-and-ip-addressing)
5. [Fedora Server 44 Installation and Initial Configuration](#5-fedora-server-44-installation-and-initial-configuration)
6. [MariaDB 11.8.8 and Galera 26.4.27 Installation and Configuration](#6-mariadb-1188-and-galera-26427-installation-and-configuration)
7. [Database and Account Initialization](#7-database-and-account-initialization)
8. [Galera Clustering Configuration (Bootstrap & Join)](#8-galera-clustering-configuration-bootstrap--join)
9. [Database Availability and Failover Mechanism (HTTP `:9200` + Local HAProxy)](#9-database-availability-and-failover-mechanism-http-9200--local-haproxy)
10. [Application Database Connection Configuration](#10-application-database-connection-configuration)
11. [Firewall, Network Isolation, and Database Security Configuration](#11-firewall-network-isolation-and-database-security-configuration)
12. [Automated Database Backup Procedures](#12-automated-database-backup-procedures)
13. [Database Restoration and Recovery Procedures](#13-database-restoration-and-recovery-procedures)
14. [Testing and Validation Procedures](#14-testing-and-validation-procedures)
15. [Failure Simulation and Recovery Procedures (Bonus C)](#15-failure-simulation-and-recovery-procedures-bonus-c)
16. [Troubleshooting Guide](#16-troubleshooting-guide)
17. [Appendix A: Bonus A — Bash & Ansible Automation Reference](#17-appendix-a-bonus-a--bash--ansible-automation-reference)

---

## 1. Overview and Objectives of the Database Deployment

### 1.1 Executive Context
In Mission 04, high availability covered only the web tier, leaving the single MariaDB server as a critical single point of failure (SPOF). This manual establishes the company's authoritative deployment standard for an **Advanced High-Availability Database Service (HA-DB)** powering **Drupal 11.4.14** using a **3-node MariaDB 11.8.8 Galera Cluster** coupled with **local HAProxy 3.0.31 database routers** and an **independent off-node logical backup and disaster recovery pipeline**.

> [!IMPORTANT]
> **Master Cross-Manual Deployment Sequence (Clean VMs, Top-to-Bottom):**
> 1. **VM & Network Bootstrap:** Manual 1 §6 (`web1`, `web2`) + Manual 2 §5 (`db1`–`db3`) + SSH keys (`web1 ↔ web2`, `web1 → db1..3`, `db3 → web1`).
> 2. **HA-DB Cluster:** Manual 2 §6 + §11.1 (`firewalld`/SELinux) → Manual 2 §8 (Galera bootstrap/join) → Manual 2 §7 (DB/accounts) → Manual 2 §9 (`:9200` + HAProxy on `web1`/`web2`).
> 3. **HA-Web Stack:** Manual 1 §7–§8 → §15 → §14 → §12–§13 (Keepalived + VIP `10.0.9.248`).
> 4. **Application & Sync:** Manual 1 §9–§11 (Drupal + `rsync`).
> 5. **Isolation, Backups & Drills:** Manual 2 §11.2 (detach DB NIC1) → Manual 2 §12–§13 (backup & DR) → Manual 1 §16–§17 & Manual 2 §14–§15.

### 1.2 Deployment Objectives
1. **Zero Data Loss (RPO = 0) on Single-Node Failure:** Replicate every committed Drupal transaction (user sessions, content nodes, configurations) synchronously across three independent Fedora Server 44 VMs (`db1`, `db2`, `db3`).
2. **Eliminate Split-Brain Divergence:** Enforce odd-node quorum (`N = 3`, majority `≥ 2/3`) so any partitioned minority node automatically halts writes rather than accepting conflicting transactions.
3. **Sub-4-Second Transparent Application Failover:** Combine a Galera-aware HTTP health responder (`:9200`, checking `wsrep_local_state = 4` + `Primary`) with local HAProxy active-backup routing on both web nodes (`127.0.0.1:3306`) so Drupal remains online and writable if `db1` crashes.
4. **Strict Defense-in-Depth Isolation:** Restrict database accounts to exact web-node private IPs (`192.168.10.11`, `192.168.10.12`), enforce `firewalld` rich rules + `SELinux = Enforcing`, and detach all temporary bridged NICs (`--nic1 none`) from `db1`–`db3` post-provisioning without losing quorum.
5. **Independent Backup & Disaster Recovery:** Protect against logical errors (`DROP TABLE`, accidental mass deletion) that Galera synchronously replicates across all three nodes via automated daily `mariadb-dump` archives with SHA-256 verification and off-node storage on `web1`.

---

## 2. Database Architecture and Design Rationale (Bonus B)

![Figure 2: 3-Node MariaDB Galera Topology and Backup Flow](../diagrams/02_ha_db_galera_topology.svg)

### 2.1 Why 3-Node MariaDB Galera Over Alternatives?

| Architecture Option | Replication Mode | Automatic Failover | Split-Brain Protection | Assessment for Drupal 11.4 Enterprise HA |
| :--- | :--- | :--- | :--- | :--- |
| Standard Async Primary-Replica | Asynchronous | Manual (or external orchestrator) | Weak (risk of stale/diverged writes) | Rejected — replication lag can lose committed Drupal sessions on crash |
| 2-Node Active-Passive Cluster | Semi-sync / DRBD | Complex STONITH fencing needed | **Vulnerable** (2-node even tie = split-brain) | Rejected — requires a 3rd witness/arbitrator anyway |
| **3-Node MariaDB Galera + Local HAProxy** | **Virtually Synchronous (Certification)** | **Automatic (`< 4s` via HAProxy `:9200`)** | **Native Odd Quorum (`2/3` majority)** | **SELECTED — Zero lag, automatic IST/SST rejoin, zero external LB SPOF** |

### 2.2 Consistency Model: Virtually Synchronous Certification-Based Replication
Galera uses **Write-Set Replication (WSREP)** with optimistic transaction certification:
1. A client commits a transaction on the active target node (`db1`).
2. Before returning `COMMIT OK` to Drupal, `db1` packages the row-level InnoDB changes (`binlog_format = ROW`) into a **write-set** and broadcasts it over TCP/UDP `4567` to `db2` and `db3`.
3. Every node runs a deterministic **certification test** against concurrent write-sets using global transaction sequence numbers (`wsrep_last_committed`). If no conflict exists, the write-set is guaranteed to commit on all 3 nodes (placed in their apply queues) and `db1` returns `COMMIT OK`.
4. **Replication Lag & Flow Control:** Because applying write-sets on peer nodes occurs asynchronously after certification, a slow peer could theoretically fall behind by milliseconds. Galera's **Flow Control** (`gcs.fc_limit`) automatically throttles new writes if any node's receive queue grows too large, bounding slave lag near zero and ensuring reads immediately following failover see every committed Drupal session and article.

### 2.3 Why Active-Backup Write Routing (`db1` Primary, `db2`/`db3` Backup) in HAProxy?
Although Galera permits multi-master writes on any node, **routing simultaneous writes from a CMS like Drupal to multiple Galera nodes is a well-documented anti-pattern**:
- Drupal frequently updates hot shared rows in `semaphore`, `cache_*`, `key_value`, and `sessions` tables.
- Concurrent writes to the same primary key on two different Galera nodes cause **optimistic certification conflicts**, forcing MariaDB to abort transactions with `ERROR 1213 (40001): Deadlock found when trying to get lock`.
- **Our Design Solution:** Both `web1` and `web2` route traffic through their local HAProxy configured with `balance first` (`db1` primary, `db2` backup, `db3` backup). All writes serialize cleanly onto `db1` (eliminating multi-writer deadlocks) while synchronously replicating to `db2` and `db3`. If `db1` fails, HAProxy cuts over to `db2` in `≤ 4s` with **zero lost commits**!

### 2.4 Quorum Math & Split-Brain Prevention
For an $N = 3$ cluster, Galera's Extended Virtual Synchrony (EVS) requires strictly more than half of the last primary component ($> N/2$, i.e., **$\ge 2$ nodes**) to maintain a **Primary Component**:
- **1 node fails (2/3 alive):** Remaining 2 nodes retain Primary Component status (`wsrep_cluster_status = Primary`, `wsrep_ready = ON`) and continue serving reads and writes uninterrupted.
- **Network partition (2 vs. 1):** The 2-node majority stays Primary; the isolated 1-node minority transitions to `Non-Primary`, immediately rejects all queries (`ERROR 1047: WSREP has not yet prepared node for application use`), and its `:9200` probe flips to `HTTP 503`. **Split-brain is mathematically impossible.**

### 2.5 Node Re-Synchronization: IST vs. SST
When a failed DB node (`db1`) returns:
- **Incremental State Transfer (IST, port `4568/tcp`):** If all transactions missed during `db1`'s downtime still reside inside a surviving peer's ring buffer (`gcache.size = 128M`), the donor streams *only* the missing write-sets over TCP `4568` without blocking donor reads/writes. Recovery completes in seconds.
- **State Snapshot Transfer (SST, port `4444/tcp`):** If the downtime gap exceeds `gcache.size` (or a brand-new node joins), Galera automatically performs a full `rsync` snapshot transfer over TCP `4444` to rebuild InnoDB state before transitioning the joiner to `wsrep_local_state = 4` (`Synced`).

### 2.6 Architectural Limitations (Explicit Engineering Disclosure)
1. **Simultaneous Loss of 2 of 3 DB Nodes:** Losing 2 DB nodes simultaneously drops quorum to `1/3` (`Non-Primary`), halting writes by design to prevent split-brain; manual operator bootstrap (`pc.bootstrap=YES` or `galera_new_cluster` on the most advanced `seqno` node) is required.
2. **All-Node Cold Shutdown Requires Ordered Bootstrap:** After powering off all 3 DB VMs, `db1` (shut down last, `safe_to_bootstrap: 1` in `/var/lib/mysql/grastate.dat`) must be started with `galera_new_cluster` before `db2` and `db3` run `systemctl start mariadb`.
3. **Intra-Cluster Traffic Encryption:** Within the isolated VirtualBox Internal Network (`drupal-private-jlpena1`), Galera replication and SQL run unencrypted for lab simplicity; multi-rack production deployments should enable Galera SSL (`socket.ssl_cert`/`socket.ssl_key`) and MariaDB TLS client certificates.
4. **Logical Error Propagation:** Galera faithfully replicates `DROP TABLE` and `DELETE FROM` to all 3 nodes in milliseconds—making Section 12's independent off-node backup mandatory.

---

## 3. Virtual Machine Specifications

| VirtualBox VM Name | Guest Hostname | Galera Node Name | RAM | vCPU | Disk (Thin VDI) | Bridged NIC 1 (`enp0s3`) | Private NIC 2 (`enp0s8`) |
| :--- | :--- | :--- | :---: | :---: | :---: | :--- | :--- |
| `jlpena1_drupal_db1` | `jlpena1-db1` | `galera_db1` | 2048 MB | 1 | 50 GB (~4.4 GB) | Temporary during setup → **`none`** | `192.168.10.21/24` |
| `jlpena1_drupal_db2` | `jlpena1-db2` | `galera_db2` | 2048 MB | 1 | 50 GB (~4.4 GB) | Temporary during setup → **`none`** | `192.168.10.22/24` |
| `jlpena1_drupal_db3` | `jlpena1-db3` | `galera_db3` | 2048 MB | 1 | 50 GB (~4.4 GB) | Temporary during setup → **`none`** | `192.168.10.23/24` |

Each DB VM receives **2048 MB RAM** (`innodb_buffer_pool_size = 512M` + `gcache.size = 128M` + OS headroom) and **1 vCPU**, keeping the full 5-node cluster at **10 GiB RAM / 7 vCPUs** comfortably inside `overlord08`'s 15 GiB RAM ceiling.

---

## 4. Network Topology and IP Addressing

All three DB nodes attach to VirtualBox Internal Network **`drupal-private-jlpena1`** (`192.168.10.0/24`) via `enp0s8`.

| Port / Protocol | Service / Purpose | Listening Hosts | Strictly Permitted Sources (`firewalld` Rich Rules) |
| :--- | :--- | :--- | :--- |
| `3306/tcp` | MariaDB Client SQL | `db1`, `db2`, `db3` (`bind-address = 192.168.10.2x`) | `192.168.10.11/32` (`web1`), `192.168.10.12/32` (`web2`) ONLY |
| `9200/tcp` | Galera HTTP Health Probe (`galera_healthcheck.py`) | `db1`, `db2`, `db3` (`192.168.10.2x:9200`) | `192.168.10.11/32`, `192.168.10.12/32` ONLY |
| `4567/tcp` & `4567/udp` | Galera Group Communication & Replication | `db1`, `db2`, `db3` | `192.168.10.21/32`, `.22/32`, `.23/32` ONLY |
| `4568/tcp` | Galera Incremental State Transfer (IST) | `db1`, `db2`, `db3` | `192.168.10.21/32`, `.22/32`, `.23/32` ONLY |
| `4444/tcp` | Galera State Snapshot Transfer (SST via `rsync`) | `db1`, `db2`, `db3` | `192.168.10.21/32`, `.22/32`, `.23/32` ONLY |
| `22/tcp` | SSH Jump-Host Administration | `db1`, `db2`, `db3` | `192.168.10.11/32`, `192.168.10.12/32` ONLY |

---

## 5. Fedora Server 44 Installation and Initial Configuration

### Purpose
Provision `jlpena1_drupal_db1`, `jlpena1_drupal_db2`, and `jlpena1_drupal_db3` from `CMSC191.vdi`, attach temporary bridged NICs (for local DNF mirror package installation from `10.0.9.18`) plus permanent internal NICs (`drupal-private-jlpena1`), assign unique identities, and configure static private IPs (`192.168.10.21–23`).

### Prerequisites
- `overlord08` SSH access (`jlpena1@10.0.9.8`), `/home/jlpena1/Downloads/CMSC191.vdi` verified, legacy Mission 04 VMs powered off.

### Procedure

#### Step 5.1 — Provision DB VMs on `overlord08`
Run for `db1`, `db2`, `db3` (or execute `automation/host/01_provision_vms.sh`):
```bash
for VM in jlpena1_drupal_db1 jlpena1_drupal_db2 jlpena1_drupal_db3; do
  mkdir -p "$HOME/VirtualBox VMs/$VM"
  VBoxManage clonemedium disk "$HOME/Downloads/CMSC191.vdi" \
    "$HOME/VirtualBox VMs/$VM/$VM.vdi" --format VDI
  VBoxManage createvm --name "$VM" --ostype Fedora_64 --register
  VBoxManage modifyvm "$VM" --memory 2048 --cpus 1 --vram 16 \
    --acpi on --ioapic on --paravirtprovider kvm --rtcuseutc on --audio-enabled off \
    --nic1 bridged --bridgeadapter1 enp3s0 --nictype1 82540EM \
    --nic2 intnet --intnet2 "drupal-private-jlpena1" --nictype2 82540EM
  VBoxManage storagectl "$VM" --name "SATA" --add sata --controller IntelAhci --portcount 2 --bootable on
  VBoxManage storageattach "$VM" --storagectl "SATA" --port 0 --device 0 \
    --type hdd --medium "$HOME/VirtualBox VMs/$VM/$VM.vdi"
  VBoxManage startvm "$VM" --type headless
done
```

#### Step 5.2 — Set Hostnames, Regenerate Cloned Identities, and Assign Static Private IPs
Inside each DB VM as `root` (replace `HOST_NAME` and `PRIV_CIDR` per node: `.21`, `.22`, `.23`):
```bash
HOST_NAME="jlpena1-db1"        # db2 -> jlpena1-db2 | db3 -> jlpena1-db3
PRIV_CIDR="192.168.10.21/24"   # db2 -> .22/24      | db3 -> .23/24

hostnamectl set-hostname "$HOST_NAME"
truncate -s 0 /etc/machine-id
systemd-machine-id-setup
rm -v /etc/ssh/ssh_host_*_key*
ssh-keygen -A
systemctl restart sshd

CONN_NAME="$(nmcli -t -f NAME,DEVICE connection show | awk -F: '$2=="enp0s8"{print $1; exit}')"
if [[ -n "$CONN_NAME" ]]; then
  nmcli connection modify "$CONN_NAME" ipv4.method manual ipv4.addresses "$PRIV_CIDR" ipv4.never-default yes autoconnect yes
  nmcli connection up "$CONN_NAME"
else
  nmcli connection add type ethernet ifname enp0s8 con-name drupal-private \
    ipv4.method manual ipv4.addresses "$PRIV_CIDR" ipv4.never-default yes autoconnect yes
  nmcli connection up drupal-private
fi

cat <<'EOF' >> /etc/hosts
192.168.10.11 jlpena1-web1
192.168.10.12 jlpena1-web2
192.168.10.21 jlpena1-db1
192.168.10.22 jlpena1-db2
192.168.10.23 jlpena1-db3
EOF

# Exchange SSH keys (on web1: copy to db1..3; on db3: copy to web1 for off-node backups)
ssh-keygen -t ed25519 -N "" -f /root/.ssh/id_ed25519
# On web1: for ip in 192.168.10.21 192.168.10.22 192.168.10.23; do ssh-copy-id root@"$ip"; done
# On db3:  ssh-copy-id root@192.168.10.11

dnf clean all && dnf makecache
```

### Expected Result
All 3 DB VMs have distinct hostnames, distinct `/etc/machine-id` values, reachable private IPs (`192.168.10.21`, `.22`, `.23`), and `SELinux = Enforcing`.

### Explanation
The bridged adapter is retained **temporarily** during package installation so DNF can fetch `mariadb-server`, `mariadb-server-galera`, and `galera` from the ICS mirror (`10.0.9.18`). It is cleanly detached in Section 11 once all packages are installed.

### Verification
```bash
hostnamectl --static && ip -br addr
ping -c 2 192.168.10.21 && ping -c 2 192.168.10.22 && ping -c 2 192.168.10.23
```

### Troubleshooting
- **Cannot ping peer DB nodes on `192.168.10.x`:** Confirm `VBoxManage showvminfo <vm> | grep NIC` shows exact internal network name `drupal-private-jlpena1` on all VMs.

---

## 6. MariaDB 11.8.8 and Galera 26.4.27 Installation and Configuration

### Purpose
Install MariaDB 11.8.8, the Galera 26.4.27 wsrep provider, and SST utilities (`rsync`, `lsof`, `socat`) on `db1`, `db2`, and `db3`, and deploy node-specific `/etc/my.cnf.d/60-galera.cnf` configurations.

### Prerequisites
- Section 5 complete on all 3 DB nodes; local DNF mirror reachable.

### Procedure
Execute on **all three DB nodes** (`db1`, `db2`, `db3`) as `root`:

```bash
dnf -y install mariadb-server mariadb-server-galera galera rsync lsof socat \
  policycoreutils-python-utils python3

# Verify Galera shared library path exists
ls -lh /usr/lib64/galera/libgalera_smm.so
```

Deploy `/etc/my.cnf.d/60-galera.cnf` on each node (adjust `bind-address`, `gmcast.listen_addr`, `wsrep_node_name`, and `wsrep_node_address` per node: `.21`/`galera_db1`, `.22`/`galera_db2`, `.23`/`galera_db3`):

```ini
[mysqld]
# Bind strictly to the private interface (never 0.0.0.0)
bind-address = 192.168.10.21
port = 3306

# InnoDB & Drupal 11.4.14 Mandatory Engine Settings
default_storage_engine = InnoDB
binlog_format = ROW
innodb_autoinc_lock_mode = 2
innodb_flush_log_at_trx_commit = 2
innodb_buffer_pool_size = 512M
transaction-isolation = READ-COMMITTED
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
max_connections = 200
max_allowed_packet = 64M

# Galera Provider Configuration
wsrep_on = ON
wsrep_provider = /usr/lib64/galera/libgalera_smm.so
wsrep_provider_options = "gcache.size=128M;gmcast.listen_addr=tcp://192.168.10.21:4567"

# Cluster Membership (identical across db1, db2, db3)
wsrep_cluster_name = "cmsc191_drupal_galera"
wsrep_cluster_address = "gcomm://192.168.10.21,192.168.10.22,192.168.10.23"

# Node Identity (unique per node)
wsrep_node_name = "galera_db1"
wsrep_node_address = "192.168.10.21"

# State Snapshot Transfer (SST) & Parallel Apply
wsrep_sst_method = rsync
wsrep_slave_threads = 2
wsrep_log_conflicts = ON
```

Add a systemd drop-in so MariaDB waits for `enp0s8` (`192.168.10.2x`) to come up on reboot (especially after detaching NIC 1), then enable MariaDB at boot (do **not** start it yet until firewalld/SELinux in Section 11.1 and bootstrap order in Section 8 are ready):
```bash
mkdir -p /etc/systemd/system/mariadb.service.d
cat <<'EOF' > /etc/systemd/system/mariadb.service.d/wait-online.conf
[Unit]
After=network-online.target
Wants=network-online.target
EOF
systemctl daemon-reload
systemctl enable mariadb
```

### Expected Result
- `mariadb --version` reports `mariadb from 11.8.8-MariaDB`.
- `/usr/lib64/galera/libgalera_smm.so` exists.
- `/etc/my.cnf.d/60-galera.cnf` is syntactically valid (`mariadbd --verbose --help >/dev/null`).

### Explanation
- `binlog_format = ROW` and `innodb_autoinc_lock_mode = 2` (interleaved auto-increment locking) are hard Galera requirements; without them `mariadbd` refuses to start or deadlocks during parallel write-set apply.
- `transaction-isolation = READ-COMMITTED` satisfies Drupal 11's Status Report requirement and avoids InnoDB gap-lock deadlocks on Drupal cache invalidation.
- `bind-address = 192.168.10.2x` ensures MariaDB listens exclusively on the private interface.

### Verification
```bash
mariadb --version
rpm -q mariadb-server mariadb-server-galera galera
ls -lh /etc/my.cnf.d/60-galera.cnf
```

### Troubleshooting
- **MariaDB ignores `60-galera.cnf`:** Confirm `/etc/my.cnf` contains `!includedir /etc/my.cnf.d` and verify with `mariadbd --print-defaults | tr ' ' '\n' | grep wsrep`.

---

## 7. Database and Account Initialization

### Purpose
Harden MariaDB (removing anonymous users and the `test` database), create the `drupal` database (`utf8mb4_unicode_ci`), and provision strictly least-privilege accounts restricted to authorized private hosts—never using `'%'` or `root` for application connections.

### Prerequisites
- Section 8 complete (Galera cluster bootstrapped and all 3 nodes Synced so DDL and `mysql.*` account creation automatically replicate to `db1`, `db2`, and `db3`).

### Procedure
Execute **once on `jlpena1-db1`** as `root` (Galera synchronously replicates every statement to `db2` and `db3`):

```sql
mariadb <<'EOSQL'
-- 1. Hardening (Galera-replicated equivalent to mariadb-secure-installation)
DROP USER IF EXISTS ''@'localhost';
DROP USER IF EXISTS ''@'jlpena1-db1';
DROP DATABASE IF EXISTS test;

-- 2. Drupal 11.4.14 Application Database
CREATE DATABASE IF NOT EXISTS `drupal`
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- 3. Dedicated Application Accounts restricted strictly to web1 & web2 private IPs
CREATE USER IF NOT EXISTS 'drupal'@'192.168.10.11' IDENTIFIED BY '<DRUPAL_DB_PASSWORD>';
CREATE USER IF NOT EXISTS 'drupal'@'192.168.10.12' IDENTIFIED BY '<DRUPAL_DB_PASSWORD>';
GRANT ALL PRIVILEGES ON `drupal`.* TO 'drupal'@'192.168.10.11';
GRANT ALL PRIVILEGES ON `drupal`.* TO 'drupal'@'192.168.10.12';

-- 4. Minimal Health-Check Account (local Unix socket only, zero data access)
CREATE USER IF NOT EXISTS 'haproxy_check'@'localhost' IDENTIFIED VIA unix_socket;
GRANT USAGE ON *.* TO 'haproxy_check'@'localhost';

-- 5. Dedicated Logical Backup Account (local socket on db3, read/dump privileges only)
CREATE USER IF NOT EXISTS 'drupal_backup'@'localhost' IDENTIFIED BY '<DRUPAL_BACKUP_PASSWORD>';
GRANT SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT ON `drupal`.* TO 'drupal_backup'@'localhost';
GRANT SELECT ON mysql.proc TO 'drupal_backup'@'localhost';
GRANT PROCESS, RELOAD ON *.* TO 'drupal_backup'@'localhost';

FLUSH PRIVILEGES;
EOSQL
```

### Expected Result
Querying `SELECT User, Host FROM mysql.user WHERE User IN ('drupal','haproxy_check','drupal_backup');` on **`db1`, `db2`, AND `db3`** returns identical rows:
```text
+---------------+---------------+
| User          | Host          |
+---------------+---------------+
| drupal        | 192.168.10.11 |
| drupal        | 192.168.10.12 |
| drupal_backup | localhost     |
| haproxy_check | localhost     |
+---------------+---------------+
```

### Explanation
Restricting `'drupal'` to `192.168.10.11` and `192.168.10.12` (never `'%'`) provides database-layer source enforcement in addition to `firewalld`. Separating `drupal_backup` and `haproxy_check` enforces the Principle of Least Privilege.

### Verification
```bash
# Run on db2 or db3 to confirm synchronous replication of schema & privileges:
mariadb -e "SHOW DATABASES LIKE 'drupal'; SELECT User, Host FROM mysql.user WHERE User IN ('drupal','haproxy_check','drupal_backup');"
```

### Troubleshooting
- **Access denied for `'drupal'@'192.168.10.11'`:** Verify `SHOW GRANTS FOR 'drupal'@'192.168.10.11';` and confirm the client connects over `enp0s8` (`ip route get 192.168.10.21`).

---

## 8. Galera Clustering Configuration (Bootstrap & Join)

### Purpose
Bootstrap the initial Primary Component on `jlpena1-db1`, sequentially join `jlpena1-db2` and `jlpena1-db3`, and verify all 3 nodes reach `wsrep_local_state = 4` (`Synced`) with `wsrep_cluster_size = 3`.

### Prerequisites
- Section 6 (`60-galera.cnf`) and Section 11 (`firewalld` rich rules + SELinux `semanage port` rules) applied on all 3 DB nodes.

### Procedure

#### Step 8.1 — Bootstrap Primary Seed Node (`jlpena1-db1`)
Run **only on `jlpena1-db1`**:
```bash
galera_new_cluster
mariadb -e "SHOW STATUS WHERE Variable_name IN ('wsrep_cluster_size','wsrep_cluster_status','wsrep_local_state_comment','wsrep_ready');"
```

#### Step 8.2 — Join Node 2 (`jlpena1-db2`)
Run **on `jlpena1-db2`** once `db1` reports `wsrep_cluster_size = 1` and `Synced`:
```bash
systemctl start mariadb
mariadb -e "SHOW STATUS WHERE Variable_name IN ('wsrep_cluster_size','wsrep_cluster_status','wsrep_local_state_comment','wsrep_ready');"
```

#### Step 8.3 — Join Node 3 (`jlpena1-db3`)
Run **on `jlpena1-db3`** once `db2` reports `wsrep_cluster_size = 2` and `Synced`:
```bash
systemctl start mariadb
mariadb -e "SHOW STATUS WHERE Variable_name IN ('wsrep_cluster_size','wsrep_cluster_status','wsrep_local_state_comment','wsrep_ready');"
```

### Expected Result
All 3 nodes report:
```text
+---------------------------+---------+
| Variable_name             | Value   |
+---------------------------+---------+
| wsrep_cluster_size        | 3       |
| wsrep_cluster_status      | Primary |
| wsrep_local_state_comment | Synced  |
| wsrep_ready               | ON      |
+---------------------------+---------+
```

### Explanation
`galera_new_cluster` passes `--wsrep-new-cluster` to `mariadbd`, instructing `db1` to initialize a new Primary Component UUID instead of waiting forever to connect to peers. **Never** run `galera_new_cluster` on `db2` or `db3`—doing so would create separate independent clusters (split-brain)! Joining `db2` and `db3` sequentially prevents simultaneous SST contention on `db1`.

### Verification
```bash
# Verify incoming cluster addresses show all 3 private IPs:
mariadb -e "SHOW STATUS LIKE 'wsrep_incoming_addresses';"
# Expected: 192.168.10.21:3306,192.168.10.22:3306,192.168.10.23:3306
```

### Troubleshooting
- **`db2` or `db3` hangs during `systemctl start mariadb`:** Inspect `journalctl -u mariadb -n 50 --no-pager` and `ausearch -m avc -ts recent`. Confirm ports `4567/tcp`, `4567/udp`, `4568/tcp`, `4444/tcp` are open in `firewalld` and labeled `mysqld_port_t` in SELinux.
- **`safe_to_bootstrap: 0` error after total cluster crash:** Inspect `/var/lib/mysql/grastate.dat` on all 3 nodes; pick the node with the highest `seqno`, set `safe_to_bootstrap: 1`, and run `galera_new_cluster` on that node only.

---

## 9. Database Availability and Failover Mechanism (HTTP `:9200` + Local HAProxy)

### Purpose
Deploy the Galera-aware HTTP health check daemon (`:9200`) on `db1`–`db3` and local HAProxy 3.0.31 (`127.0.0.1:3306`) on `web1` and `web2` so Drupal automatically fails over to a healthy `Synced` Primary node within `≤ 4 seconds` upon any database node fault.

### Prerequisites
- Sections 7–8 complete on all 3 DB nodes; `haproxy` installed on `web1` and `web2`.

### Procedure

#### Step 9.1 — Deploy `galera_healthcheck.py` and `galera-healthcheck.service` on `db1`, `db2`, `db3`
Create the unprivileged `haproxy_check` system user (required so `SO_PEERCRED` matches `'haproxy_check'@'localhost'`), then deploy `/usr/local/bin/galera_healthcheck.py` (adjust `BIND_HOST` and `NODE_NAME` per node: `.21`/`galera_db1`, `.22`/`galera_db2`, `.23`/`galera_db3`):
```bash
id -u haproxy_check >/dev/null 2>&1 || useradd -r -s /sbin/nologin haproxy_check

cat <<'EOF' > /usr/local/bin/galera_healthcheck.py
#!/usr/bin/env python3
import http.server
import socketserver
import subprocess

BIND_HOST = "192.168.10.21"   # .22 on db2 | .23 on db3
BIND_PORT = 9200
NODE_NAME = "galera_db1"      # galera_db2 on db2 | galera_db3 on db3
CHECK_SQL = (
    "SHOW STATUS WHERE Variable_name IN "
    "('wsrep_local_state','wsrep_cluster_status','wsrep_ready','wsrep_cluster_size'); "
    "SHOW VARIABLES LIKE 'read_only';"
)

def check_galera_health():
    try:
        proc = subprocess.run(
            ["/usr/bin/mariadb", "-u", "haproxy_check", "-N", "-B", "-e", CHECK_SQL],
            capture_output=True, text=True, timeout=2, check=False,
        )
        if proc.returncode != 0:
            return False, f"mariadb client error: {proc.stderr.strip()}\n"
        metrics = dict(line.split("\t", 1) for line in proc.stdout.strip().splitlines() if "\t" in line)
        local_state = metrics.get("wsrep_local_state", "").strip()
        cluster_status = metrics.get("wsrep_cluster_status", "").strip()
        wsrep_ready = metrics.get("wsrep_ready", "").strip()
        cluster_size = metrics.get("wsrep_cluster_size", "0").strip()
        read_only = metrics.get("read_only", "ON").strip()
        healthy = (local_state == "4" and cluster_status == "Primary" and wsrep_ready == "ON" and read_only == "OFF")
        return healthy, f"node={NODE_NAME} state={local_state} status={cluster_status} ready={wsrep_ready} size={cluster_size} read_only={read_only}\n"
    except Exception as exc:
        return False, f"exception: {exc}\n"

class HealthHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        healthy, body = check_galera_health()
        payload = body.encode("utf-8")
        self.send_response(200 if healthy else 503)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
    def log_message(self, format, *args):
        return

class ReusableTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True

if __name__ == "__main__":
    with ReusableTCPServer((BIND_HOST, BIND_PORT), HealthHandler) as httpd:
        httpd.serve_forever()
EOF
chmod 0755 /usr/local/bin/galera_healthcheck.py

cat <<'EOF' > /etc/systemd/system/galera-healthcheck.service
[Unit]
Description=Galera Synced/Primary HTTP Health Check Daemon (port 9200)
After=network-online.target mariadb.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 /usr/local/bin/galera_healthcheck.py
Restart=always
RestartSec=2
User=haproxy_check

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now galera-healthcheck.service
```

#### Step 9.2 — Configure Local HAProxy 3.0.31 on `jlpena1-web1` and `jlpena1-web2`
```bash
dnf -y install haproxy mariadb
setsebool -P haproxy_connect_any 1

cat <<'EOF' > /etc/haproxy/haproxy.cfg
global
    log         127.0.0.1 local2
    chroot      /var/lib/haproxy
    pidfile     /var/run/haproxy.pid
    maxconn     1024
    user        haproxy
    group       haproxy
    daemon
    stats socket /var/lib/haproxy/stats

defaults
    log                     global
    mode                    tcp
    option                  tcplog
    option                  dontlognull
    retries                 3
    timeout connect         5s
    timeout client          60s
    timeout server          60s
    timeout check           3s

listen stats
    bind 127.0.0.1:8404
    mode http
    stats enable
    stats uri /stats
    stats refresh 5s
    stats show-node

listen galera_cluster
    bind 127.0.0.1:3306
    mode tcp
    balance first
    option httpchk GET /
    http-check expect status 200
    default-server port 9200 inter 2s fastinter 1s downinter 2s fall 2 rise 2 on-marked-down shutdown-sessions
    server jlpena1-db1 192.168.10.21:3306 check
    server jlpena1-db2 192.168.10.22:3306 check backup
    server jlpena1-db3 192.168.10.23:3306 check backup
EOF

haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl enable --now haproxy
```

### Expected Result
- `curl -i http://192.168.10.21:9200/` from `web1` returns `HTTP/1.0 200 OK` with `node=galera_db1 state=4 status=Primary ready=ON size=3 read_only=OFF`.
- `curl -s "http://127.0.0.1:8404/stats;csv" | grep galera_cluster` shows `jlpena1-db1` **UP** (active) and `jlpena1-db2`/`jlpena1-db3` **UP** (backup).
- Querying `mariadb -h 127.0.0.1 -P 3306 -u drupal -p -e "SELECT @@hostname;"` returns `jlpena1-db1`.

### Explanation
A plain TCP check or `option mysql-check` only verifies the MySQL TCP handshake—it would falsely route Drupal writes to a `Non-Primary` or `Donor` Galera node! Querying `wsrep_local_state = 4`, `wsrep_cluster_status = Primary`, `wsrep_ready = ON`, and `read_only = OFF` via `:9200` guarantees HAProxy sends traffic **exclusively** to a fully synchronized Primary node. Adding `on-marked-down shutdown-sessions` immediately severs hung TCP sockets upon `db1` failure so PHP reconnects instantaneously to `db2`.

### Verification
```bash
# On web1 and web2:
haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl is-active haproxy
for ip in 192.168.10.21 192.168.10.22 192.168.10.23; do curl -sS "http://${ip}:9200/"; done
mariadb -h 127.0.0.1 -P 3306 -u drupal -p -e "SELECT @@hostname, @@wsrep_node_name;"
```

### Troubleshooting
- **HAProxy marks all DB nodes `DOWN` (`L4CON` or `L7STS`):** Check `curl -v http://192.168.10.21:9200/` from `web1`; verify `galera-healthcheck.service` is active and port `9200/tcp` is allowed from `192.168.10.11`/`12` in DB `firewalld`.

---

## 10. Application Database Connection Configuration

### Purpose
Point Drupal 11.4.14 on both `web1` and `web2` to their local HAProxy endpoint (`127.0.0.1:3306`) and document how Drupal handles transient database interruptions.

### Prerequisites
- Section 9 complete; Manual 1 §9 (`settings.local.php`) staged.

### Procedure
In `/var/www/drupal/sites/default/settings.local.php` on **both** `web1` and `web2`, configure:
```php
$databases['default']['default'] = [
  'database' => 'drupal',
  'username' => 'drupal',
  'password' => '<DRUPAL_DB_PASSWORD>',
  'prefix' => '',
  'host' => '127.0.0.1',
  'port' => '3306',
  'isolation_level' => 'READ COMMITTED',
  'driver' => 'mysql',
  'namespace' => 'Drupal\\mysql\\Driver\\Database\\mysql',
  'autoload' => 'core/modules/mysql/src/Driver/Database/mysql/',
  'init_commands' => [
    'isolation_level' => 'SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED',
  ],
];
```

### Expected Result
Drupal opens short-lived TCP connections to `127.0.0.1:3306` on every HTTP request; HAProxy transparently forwards them to the highest-priority `Synced` Galera node.

### Explanation: Application Behavior During Temporary DB Unavailability
- **Single DB Node Crash (`db1` killed):** In-flight SQL requests during the `2–4s` health-probe detection window receive a TCP reset (`on-marked-down shutdown-sessions`); the very next HTTP request (~3s later) lands cleanly on `db2` with zero application configuration change and zero PHP restart.
- **Total Quorum Loss (2 of 3 DB nodes down):** All three `:9200` probes return `HTTP 503`; HAProxy refuses `127.0.0.1:3306`; Drupal gracefully renders an HTTP 500 error rather than risking partial/corrupted writes, and `check_drupal.sh` marks the web tier unhealthy until DB quorum is restored.

### Verification
```bash
grep -E "host|port|isolation_level" /var/www/drupal/sites/default/settings.local.php
curl -sS -I http://10.0.9.248/user/login | head -n 1
```

### Troubleshooting
- **Drupal uses Unix socket instead of TCP:** Never specify `'host' => 'localhost'` in PHP PDO (`localhost` triggers Unix socket `/var/lib/mysql/mysql.sock`); ALWAYS use `'host' => '127.0.0.1'` so PHP routes over TCP to HAProxy!

---

## 11. Firewall, Network Isolation, and Database Security Configuration

### Purpose
Lock down `db1`, `db2`, and `db3` with least-privilege `firewalld` rich rules, `SELinux = Enforcing` port definitions, and **quorum-safe rolling detachment** of their temporary bridged NICs (`--nic1 none`) so no DB node is directly exposed to the ICS lab LAN (`10.0.9.0/24`).

### Prerequisites
- All required packages (`mariadb-server`, `mariadb-server-galera`, `galera`, `rsync`, `python3`) installed on `db1`–`db3`, and Galera cluster healthy (`wsrep_cluster_size = 3`).
- Passwordless SSH jump access from `jlpena1-web1` to `192.168.10.21–23` verified!

### Procedure

#### Step 11.1 — Firewalld Rich Rules & SELinux Port Labeling (All 3 DB Nodes)
```bash
systemctl enable --now firewalld

# Allow 3306 (SQL), 9200 (Probe), 22 (Jump SSH) strictly from web1 & web2
for SRC in 192.168.10.11 192.168.10.12; do
  for PORT in 3306 9200 22; do
    firewall-cmd --permanent --add-rich-rule="rule family='ipv4' source address='${SRC}/32' port protocol='tcp' port='${PORT}' accept"
  done
done

# Allow Galera replication ports strictly between db1, db2, db3
for SRC in 192.168.10.21 192.168.10.22 192.168.10.23; do
  firewall-cmd --permanent --add-rich-rule="rule family='ipv4' source address='${SRC}/32' port protocol='tcp' port='4567' accept"
  firewall-cmd --permanent --add-rich-rule="rule family='ipv4' source address='${SRC}/32' port protocol='udp' port='4567' accept"
  firewall-cmd --permanent --add-rich-rule="rule family='ipv4' source address='${SRC}/32' port protocol='tcp' port='4568' accept"
  firewall-cmd --permanent --add-rich-rule="rule family='ipv4' source address='${SRC}/32' port protocol='tcp' port='4444' accept"
done

# Remove unrestricted default ssh/cockpit services once managing via enp0s8 from web1/web2
firewall-cmd --permanent --remove-service=ssh --remove-service=cockpit || true
firewall-cmd --reload

# Label Galera ports for SELinux Enforcing mode
semanage port -a -t mysqld_port_t -p tcp 4567 2>/dev/null || semanage port -m -t mysqld_port_t -p tcp 4567
semanage port -a -t mysqld_port_t -p udp 4567 2>/dev/null || semanage port -m -t mysqld_port_t -p udp 4567
semanage port -a -t mysqld_port_t -p tcp 4568 2>/dev/null || semanage port -m -t mysqld_port_t -p tcp 4568
semanage port -a -t mysqld_port_t -p tcp 4444 2>/dev/null || semanage port -m -t mysqld_port_t -p tcp 4444
getsebool mysql_connect_any >/dev/null 2>&1 && setsebool -P mysql_connect_any 1 || true
```

#### Step 11.2 — Quorum-Safe Rolling Detachment of Bridged NIC 1 (`overlord08`)
Execute `./automation/host/02_detach_db_bridged.sh` on `overlord08` (detaches `db3` → `db2` → `db1` **one VM at a time**):
```bash
# The script performs the rolling sequence automatically (db3 -> db2 -> db1):
# for each node it powers off cleanly, detaches NIC 1, reboots, then waits.
# With --check-host it POLLS the node's :9200 probe until Synced; otherwise it
# requires interactive confirmation and REFUSES to run non-interactively.
./automation/host/02_detach_db_bridged.sh --check-host root@<web1-bridged-ip>

# Equivalent manual sequence for ONE node (repeat for db3, db2, then db1):
VBoxManage controlvm "jlpena1_drupal_db3" acpipowerbutton
VBoxManage modifyvm "jlpena1_drupal_db3" --nic1 none
VBoxManage showvminfo "jlpena1_drupal_db3" | grep -E "NIC [12]:"
VBoxManage startvm "jlpena1_drupal_db3" --type headless
# Verify wsrep_cluster_size=3 before proceeding to db2, then db1!
```

### Expected Result
- `for vm in jlpena1_drupal_db{1,2,3}; do echo "=== $vm ==="; VBoxManage showvminfo "$vm" | grep -E "NIC [12]:"; done` shows `NIC 1: disabled` and `NIC 2: Attachment: Internal Network 'drupal-private-jlpena1'`.
- Galera stays at `≥ 2/3` quorum throughout the entire rolling operation—**zero Drupal downtime**.
- DB nodes are reachable **exclusively** over `192.168.10.0/24` via SSH jump from `web1`/`web2` (`ssh -J root@<web1-ip> root@192.168.10.21`).

### Explanation
Detaching all 3 DB NICs simultaneously would shut down the entire cluster and require a manual `galera_new_cluster` bootstrap. Rolling detachment (`db3 → db2 → db1`) proves live quorum resilience in action while permanently eliminating external LAN attack surface on the database tier.

### Verification
```bash
# On db1 (via ssh from web1):
ip -br addr                  # Must show ONLY lo and enp0s8 (192.168.10.21/24)
getenforce                   # Must show Enforcing
firewall-cmd --list-rich-rules
```

### Troubleshooting
- **Locked out of DB VM after detaching NIC1:** Verify SSH from `web1` (`ssh root@192.168.10.21`). For emergency maintenance, run `./automation/host/02_detach_db_bridged.sh --reattach jlpena1_drupal_db1` on `overlord08`.

---

## 12. Automated Database Backup Procedures

### Purpose
Establish an automated logical backup pipeline completely **independent of Galera replication**, executing on non-primary node `jlpena1-db3` with gzip compression, SHA-256 checksums, 7-day retention pruning, and off-node archiving to `jlpena1-web1:/var/backups/drupal-db/`.

### Prerequisites
- `drupal_backup@localhost` created (Section 7) and passwordless SSH authorized from `db3` to `web1` (`192.168.10.11`).

### Procedure
1. Create a mode-`0600` MariaDB credentials file on `jlpena1-db3` (prevents passwords leaking into `ps aux`):
   ```bash
   cat <<'EOF' > /root/.my.cnf.backup
   [client]
   user=drupal_backup
   password=<DRUPAL_BACKUP_PASSWORD>
   EOF
   chmod 0600 /root/.my.cnf.backup
   ```
2. Install `automation/scripts/backup_drupal_db.sh` and `automation/scripts/restore_drupal_db.sh` into `/usr/local/bin/` (`chmod 0750`) on `db3`.
3. Install `/etc/systemd/system/drupal-db-backup.service` and `/etc/systemd/system/drupal-db-backup.timer` on `db3` and enable:
   ```bash
   cat <<'EOF' > /etc/systemd/system/drupal-db-backup.service
   [Unit]
   Description=Automated MariaDB Galera Off-Node Backup (Drupal 11.4.14)
   After=network-online.target mariadb.service
   Wants=network-online.target

   [Service]
   Type=oneshot
   Environment="BACKUP_DIR=/var/backups/drupal-db"
   Environment="OFFNODE_HOST=192.168.10.11"
   Environment="OFFNODE_USER=root"
   Environment="OFFNODE_DIR=/var/backups/drupal-db"
   Environment="DB_NAME=drupal"
   Environment="DB_USER=drupal_backup"
   Environment="RETENTION_DAYS=7"
   ExecStart=/usr/local/bin/backup_drupal_db.sh
   Nice=15
   IOSchedulingClass=best-effort
   EOF

   cat <<'EOF' > /etc/systemd/system/drupal-db-backup.timer
   [Unit]
   Description=Daily Automated MariaDB Galera Off-Node Backup Timer

   [Timer]
   OnCalendar=*-*-* 02:00:00
   Persistent=true
   RandomizedDelaySec=120
   Unit=drupal-db-backup.service

   [Install]
   WantedBy=timers.target
   EOF

   systemctl daemon-reload
   systemctl enable --now drupal-db-backup.timer
   # Trigger immediate verification run:
   systemctl start drupal-db-backup.service
   ```

### Backup Policy Specification

| Parameter | Policy Value | Rationale |
| :--- | :--- | :--- |
| Execution Node | `jlpena1-db3` (Non-Primary Write Node) | Offloads dump I/O and CPU away from active write target `db1` |
| Consistency Method | `mariadb-dump --single-transaction --quick --routines --triggers --events` | Consistent point-in-time InnoDB MVCC snapshot without locking tables |
| Integrity Verification | `gzip -t` + `sha256sum` (verified locally AND remotely after SCP) | Detects truncation or silent bit-rot before a disaster occurs |
| Frequency | Daily at `02:00` (`systemd` timer) + on-demand pre-change runs | Predictable RPO ≤ 24h for logical corruption; `Persistent=true` catches missed runs |
| Retention | 7 days (automated `find -mtime +7 -delete` on both `db3` and `web1`) | Prevents disk exhaustion while maintaining a 1-week rollback window |
| Off-Node Archive | `jlpena1-web1:/var/backups/drupal-db/` (`0700`) | Survives complete loss of the database tier |

### Expected Result
- Both `db3:/var/backups/drupal-db/` and `web1:/var/backups/drupal-db/` contain `drupal_YYYYMMDD_HHMMSS.sql.gz` and `drupal_YYYYMMDD_HHMMSS.sql.gz.sha256`.
- `sha256sum -c drupal_*.sql.gz.sha256` outputs `OK` on both nodes.

### Verification
```bash
systemctl list-timers drupal-db-backup.timer
ls -lh /var/backups/drupal-db/
cd /var/backups/drupal-db && sha256sum -c "$(ls -1t drupal_*.sql.gz.sha256 | head -n 1)"
```

### Troubleshooting
- **Backup script aborts with `wsrep_local_state != 4`:** Intentional safety guard—wait for `db3` to finish IST/SST and reach `Synced` before dumping.

---

## 13. Database Restoration and Recovery Procedures

### Purpose
Document and verify end-to-end restoration of the Drupal database from a checksum-verified off-node backup following logical corruption or accidental data destruction.

### Prerequisites
- Verified `.sql.gz` + `.sql.gz.sha256` archive on `db3` or `web1:/var/backups/drupal-db/`.
- At least 2 of 3 Galera nodes in `Primary` component.

### Procedure
1. If restoring from the off-node archive on `web1`, copy both `.sql.gz` and `.sha256` to `db3:/var/backups/drupal-db/`:
   ```bash
   scp /var/backups/drupal-db/drupal_<TIMESTAMP>.sql.gz* root@192.168.10.23:/var/backups/drupal-db/
   ```
2. On `jlpena1-db3`, execute the verified restore script:
   ```bash
   /usr/local/bin/restore_drupal_db.sh /var/backups/drupal-db/drupal_<TIMESTAMP>.sql.gz
   ```
3. Confirm restored table count and Drupal content rows across **all three** Galera nodes (`db1`, `db2`, `db3`), then clear Drupal caches if needed and verify `http://10.0.9.248/`.

### Expected Result
- `sha256sum -c` passes (`OK`), `gzip -t` passes, `mariadb` imports cleanly, and Galera automatically replicates all restored tables back to `db1` and `db2` within seconds.

### Explanation
Because `restore_drupal_db.sh` streams SQL directly into a `Primary` Galera node, every `CREATE TABLE` and `INSERT` is replicated synchronously across the entire 3-node cluster—no manual copy to `db1` or `db2` is needed.

### Verification
```bash
for ip in 192.168.10.21 192.168.10.22 192.168.10.23; do
  ssh root@"$ip" "hostname; mariadb drupal -N -B -e 'SELECT COUNT(*) AS nodes FROM node_field_data;'"
done
```

### Troubleshooting
- **Foreign key or table lock error during restore:** Ensure `mariadb-dump` was created with `--databases drupal` (which emits `DROP TABLE IF EXISTS` and `SET FOREIGN_KEY_CHECKS=0`).

---

## 14. Testing and Validation Procedures

Execute from `jlpena1-web1`:
1. **Cluster Quorum & Sync Check:**
   ```bash
   for ip in 192.168.10.21 192.168.10.22 192.168.10.23; do
     curl -sS "http://${ip}:9200/"
   done
   ```
2. **Synchronous Write Propagation Test:**
   Create a new Drupal article via `http://10.0.9.248/node/add/article` titled **"Galera Sync Baseline"** and immediately query `node_field_data` on `db1`, `db2`, and `db3`:
   ```bash
   for ip in 192.168.10.21 192.168.10.22 192.168.10.23; do
     ssh root@"$ip" "hostname && mariadb drupal -e \"SELECT nid, title, status FROM node_field_data;\""
   done
   ```
   All 3 DB nodes return the exact same row instantaneously (0ms observable lag).
3. **Full Automated Verification:**
   ```bash
   cd /root/cmsc191-automation/ansible && ansible-playbook -e @/root/secrets.yml playbooks/04_verify_cluster.yml
   ```

---

## 15. Failure Simulation and Recovery Procedures (Bonus C)

All drills below provide direct empirical proof for **Bonus C (+10%)** and can be executed manually or via `automation/scripts/fail_drill_helper.sh`.

### Drill 15.1 — Controlled Primary DB Node Failure (`db1` Crash → Auto-Failover to `db2`)
- **Purpose:** Prove 2/3 Galera quorum retention, automatic HAProxy `:9200` failover to `db2`, zero Drupal downtime, and zero data loss upon `db1` IST rejoin.
- **Procedure:**
  1. Confirm baseline: `mariadb -h 127.0.0.1 -P 3306 -u drupal -p -e "SELECT @@hostname;"` → `jlpena1-db1`.
  2. Kill primary DB node `db1` (either `ssh root@192.168.10.21 "systemctl stop mariadb"` OR hard VM crash `VBoxManage controlvm jlpena1_drupal_db1 poweroff` on `overlord08`).
  3. Wait 4 seconds and verify:
     ```bash
     # Probe shows db1 DOWN/503, db2 & db3 Primary with size=2:
     curl -sS http://192.168.10.22:9200/
     # HAProxy automatically routes Drupal queries to db2:
     mariadb -h 127.0.0.1 -P 3306 -u drupal -p -e "SELECT @@hostname, @@wsrep_node_name;"
     ```
  4. **Write During Outage:** In `work01` browser at `http://10.0.9.248/node/add/article`, publish a new article titled **"Written During DB1 Outage"**! Confirm it saves with HTTP 200 and replicates to `db2` and `db3`.
  5. **Recover `db1` (Automatic IST Rejoin):**
     Start `db1` (`systemctl start mariadb` or `VBoxManage startvm jlpena1_drupal_db1 --type headless`). Wait ~10s and confirm:
     - `wsrep_cluster_size = 3` and `wsrep_local_state = 4` (`Synced`) on all 3 nodes.
     - Querying `db1` directly (`ssh root@192.168.10.21 "mariadb drupal -e 'SELECT nid, title FROM node_field_data;'"`) displays **"Written During DB1 Outage"**—proving automatic zero-loss IST catch-up!

### Drill 15.2 — Disaster Recovery Drill (Replicated `DROP TABLE` → Off-Node Backup Restore)
- **Purpose:** Prove why replication is NOT a backup and demonstrate complete recovery from a logical disaster.
- **Procedure:**
  1. Run `/usr/local/bin/backup_drupal_db.sh` on `db3` and note the timestamped archive + SHA-256 digest on `web1:/var/backups/drupal-db/`.
  2. Simulate human catastrophe on `db1`:
     ```bash
     ssh root@192.168.10.21 "mariadb drupal -e 'DROP TABLE node_field_data;'"
     ```
  3. Confirm catastrophe replicated synchronously to `db2` and `db3` (`SHOW TABLES LIKE 'node_field_data';` returns empty on all 3 nodes, and `http://10.0.9.248/` errors).
  4. Restore cleanly from the verified backup:
     ```bash
     ssh root@192.168.10.23 "/usr/local/bin/restore_drupal_db.sh /var/backups/drupal-db/drupal_<TIMESTAMP>.sql.gz"
     ```
  5. Reload `http://10.0.9.248/` in `work01` browser and query all 3 DB nodes—all articles (including **"Written During DB1 Outage"**) are completely restored across `db1`, `db2`, and `db3`!

---

## 16. Troubleshooting Guide

| Symptom | Diagnostic Commands | Likely Root Cause & Resolution |
| :--- | :--- | :--- |
| Node fails to join Galera (`wsrep_cluster_size` stays 1) | `journalctl -u mariadb -n 60`; `firewall-cmd --list-rich-rules`; `semanage port -l \| grep mysqld` | Missing `4567/4568/4444` rich rule or SELinux `mysqld_port_t` label; mismatched `wsrep_cluster_name`. |
| `ERROR 1047: WSREP has not yet prepared node` | `mariadb -e "SHOW STATUS LIKE 'wsrep_cluster_status';"` | Node lost quorum (`Non-Primary`, e.g., 2 of 3 nodes down). Restore peer nodes; if all 3 crashed, bootstrap highest-`seqno` node. |
| HAProxy fails to bind `127.0.0.1:3306` | `journalctl -u haproxy -n 30`; `ss -tlnp \| grep 3306`; `getsebool haproxy_connect_any` | Local `mariadb` still running on web node (stop & disable it) OR `haproxy_connect_any` boolean is `off`. |
| `:9200` probe returns `503` while MariaDB is running | `curl -i http://192.168.10.21:9200/`; `systemctl status galera-healthcheck` | Node is in `Donor/Desynced` (state 2) or `Non-Primary` — expected HA protection! Wait for SST/IST to finish. |
| `mariadb` fails after cold boot of all 3 VMs | `cat /var/lib/mysql/grastate.dat` on `db1`–`db3` | Normal Galera safety interlock after full shutdown. Run `galera_new_cluster` on node with `safe_to_bootstrap: 1` (`db1`), then `systemctl start mariadb` on `db2` & `db3`. |
| `wsrep_on = 0` / `Plugin 'wsrep-provider' is disabled` despite `60-galera.cnf` | `my_print_defaults mysqld \| grep -E 'wsrep_on\|bind-address'`; `ls /etc/my.cnf.d/galera.cnf` | Fedora ships `/etc/my.cnf.d/galera.cnf` (`wsrep_on=0`, `bind-address=0.0.0.0`) and it is included **after** `60-galera.cnf` (alphabetical `includedir`). Rename it: `mv /etc/my.cnf.d/galera.cnf{,.disabled}` then restart. |

---

## 17. Appendix A: Bonus A — Bash & Ansible Automation Reference

### A.1 Automation Artifacts Covering HA-DB
| Artifact Path | Execution Host | Responsibility |
| :--- | :--- | :--- |
| `automation/host/01_provision_vms.sh` | `overlord08` (`jlpena1`) | Clones `CMSC191.vdi` into `db1`, `db2`, `db3` (`2048 MB / 1 vCPU`) |
| `automation/host/02_detach_db_bridged.sh` | `overlord08` (`jlpena1`) | Rolling quorum-safe `--nic1 none` detachment (`db3 → db2 → db1`) + `--reattach` helper |
| `automation/host/03_cluster_power.sh` | `overlord08` (`jlpena1`) | Shuts down `db3 → db2 → db1` (leaving `safe_to_bootstrap=1` on `db1`) |
| `automation/ansible/playbooks/01_deploy_galera_db.yml` | `jlpena1-web1` (`root`) | Installs MariaDB 11.8 + Galera 26.4, firewalld rich rules, SELinux ports, bootstrap `db1`, join `db2`/`db3`, DB/user init, `:9200` daemon |
| `automation/ansible/playbooks/03_configure_backups.yml` | `jlpena1-web1` (`root`) | Configures `db3` backup script, `.my.cnf.backup` (`0600`), daily timer, initial run, & off-node SHA-256 verification on `web1` |
| `automation/scripts/backup_drupal_db.sh` | `jlpena1-db3` (`root`) | Parameterized logical dump, `gzip -t`, `sha256sum`, 7-day pruning, SCP off-node verify |
| `automation/scripts/restore_drupal_db.sh` | `jlpena1-db3` (`root`) | Mandatory SHA-256 & quorum validation prior to streaming restore |

### A.2 Execution & Idempotency Verification
```bash
# On jlpena1-web1 (Ansible Control Node):
cd /root/cmsc191-automation/ansible
ansible-playbook -e @/root/secrets.yml playbooks/01_deploy_galera_db.yml
# (After Playbook 02 & Drupal Web Installer:)
ansible-playbook -e @/root/secrets.yml playbooks/03_configure_backups.yml
ansible-playbook -e @/root/secrets.yml playbooks/04_verify_cluster.yml

# On overlord08 (after Playbooks 01-03 complete):
./automation/host/02_detach_db_bridged.sh
```

### A.3 Variables, Prerequisites, and Limitations
- **Variables:** Driven centrally from `automation/ansible/inventory/group_vars/all.yml` (`galera_nodes`, `galera_cluster_name`, `galera_gcache_size`, `galera_healthcheck_port`, `backup_retention_days`) with secret overrides supplied via `-e @/root/secrets.yml` or Ansible Vault.
- **Limitations:** Playbook `01_deploy_galera_db.yml` requires temporary bridged NICs attached on `db1`–`db3` for initial DNF package installation from `10.0.9.18`; after `02_detach_db_bridged.sh` removes NIC1, subsequent re-runs of Playbook `01`, `03`, and `04` operate purely over `192.168.10.0/24` (with packages already present).
