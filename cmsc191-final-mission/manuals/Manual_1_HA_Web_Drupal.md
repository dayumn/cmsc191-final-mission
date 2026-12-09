# Manual 1 — High-Availability Web Service (HA-Web) Installation & Configuration Manual
## Active-Passive Drupal 11.4.14 Enterprise Infrastructure on Fedora Server 44

| Document Metadata | Value |
| :--- | :--- |
| **Document ID** | `CMSC191-FM-MAN1-HAWEB` |
| **Course / Institution** | CMSC 191 — Institute of Computer Science, UP Los Baños |
| **Author / Role** | Justin Dayne Bryant L. Pena (`jlpena1`) — Vice President for DevOps |
| **FOSS Application** | Drupal 11.4.14 (Option 3) |
| **Operating System** | Fedora Server 44 (Kernel `7.2.5-200.fc44`, SELinux `Enforcing`) |
| **Core Stack** | Apache HTTP Server (`httpd`), PHP 8.5 (`php-fpm`), Keepalived 2.2.8, Local HAProxy 3.0.31 |
| **Target Hypervisor** | Oracle VirtualBox (Headless CLI) on `overlord08` (`10.0.9.8`) |
| **Companion Document** | [Manual 2 — High-Availability Database (HA-DB) Installation Manual](Manual_2_HA_DB_MariaDB_Galera.md) |

---

## Table of Contents

1. [Overview and Objectives of the Deployment](#1-overview-and-objectives-of-the-deployment)
2. [Selected FOSS Application and Software Requirements](#2-selected-foss-application-and-software-requirements)
3. [Proposed Active-Passive HA-Web Architecture](#3-proposed-active-passive-ha-web-architecture)
4. [Virtual Machine Specifications](#4-virtual-machine-specifications)
5. [Network Topology and IP Addressing](#5-network-topology-and-ip-addressing)
6. [Fedora Server 44 Installation and Initial Configuration](#6-fedora-server-44-installation-and-initial-configuration)
7. [Apache HTTP Server (`httpd`) Installation and Configuration](#7-apache-http-server-httpd-installation-and-configuration)
8. [Application Runtime (PHP 8.5) and Dependency Installation](#8-application-runtime-php-85-and-dependency-installation)
9. [Drupal 11.4.14 Installation and Configuration](#9-drupal-11414-installation-and-configuration)
10. [Deployment and Synchronization of Application Files](#10-deployment-and-synchronization-of-application-files)
11. [Session and Application-State Handling](#11-session-and-application-state-handling)
12. [Active-Passive HA Configuration (Keepalived 2.2.8)](#12-active-passive-ha-configuration-keepalived-228)
13. [Virtual IP Configuration](#13-virtual-ip-configuration)
14. [Health Checks and Failover Policies](#14-health-checks-and-failover-policies)
15. [Firewall and Security Configuration](#15-firewall-and-security-configuration)
16. [Testing and Validation Procedures](#16-testing-and-validation-procedures)
17. [Failure Simulation and Recovery Procedures](#17-failure-simulation-and-recovery-procedures)
18. [Troubleshooting Guide](#18-troubleshooting-guide)
19. [Appendix A: Bonus A — Bash & Ansible Automation Reference](#19-appendix-a-bonus-a--bash--ansible-automation-reference)

---

## 1. Overview and Objectives of the Deployment

### 1.1 Executive Context
This manual establishes the authoritative, reproducible company deployment standard for building an **Active-Passive High-Availability Web Service (HA-Web)** hosting **Drupal 11.4.14** on **Fedora Server 44** inside **Oracle VirtualBox**. Any DevOps engineer can construct, validate, and operate the entire web tier from clean Fedora Server virtual machines strictly by following the procedures in this document—without oral guidance or external assumptions.

> [!IMPORTANT]
> **Master Cross-Manual Deployment Sequence (Clean VMs, Top-to-Bottom):**
> Because HA-Web and HA-DB interact at the database, proxy, and firewall layers, follow this exact order when building manually from scratch:
> 1. **VM & Network Bootstrap:** Manual 1 §6 (`web1`, `web2`) + Manual 2 §5 (`db1`–`db3`) + SSH key exchange (`web1 ↔ web2`, `web1 → db1..3`, `db3 → web1`).
> 2. **HA-DB Cluster:** Manual 2 §6 + §11.1 (`firewalld`/SELinux) → Manual 2 §8 (Galera bootstrap/join) → Manual 2 §7 (DB/accounts) → Manual 2 §9 (`:9200` + HAProxy on `web1`/`web2`).
> 3. **HA-Web Stack:** Manual 1 §7 (`httpd`) → §8 (PHP 8.5) → §15 (`firewalld` + SELinux booleans) → §14 (`check_drupal.sh`) → §12–§13 (Keepalived + VIP `10.0.9.248`).
> 4. **Application & Sync:** Manual 1 §9 (Drupal 11.4.14 + web installer via VIP) → §10 (`rsync` timer) → §11 (sessions).
> 5. **Isolation, Backups & Drills:** Manual 2 §11.2 (detach DB NIC1) → Manual 2 §12–§13 (backup & DR) → Manual 1 §16–§17 & Manual 2 §14–§15.

### 1.2 Deployment Objectives
1. **Eliminate Web-Tier Single Points of Failure:** Deploy two independent, identically configured web servers (`jlpena1-web1` and `jlpena1-web2`) behind a single stable Floating Virtual IP (`10.0.9.248/24`).
2. **Enforce Multi-Layer Failure Detection:** Automatically fail over within `< 4 seconds` across three distinct fault domains—Layer 1 (VM/host crash), Layer 2 (`httpd` or `php-fpm` daemon crash), and Layer 3 (Drupal HTTP 500 / database bootstrap failure).
3. **Guarantee Session and Uploaded-Asset Continuity:** Preserve authenticated user sessions, published content, and uploaded media across failover without relying on fragile single-node NFS mounts co-located on a database host.
4. **Maintain Mandatory Security Posture:** Operate with `SELinux = Enforcing`, strict `firewalld` rules, least-privilege application database accounts, and zero plaintext credentials in documentation or version control.
5. **Provide Repeatable Automation (Bonus A):** Pair every manual procedure with parameterized, idempotent Bash scripts and Ansible playbooks.

### 1.3 Compliance with Mandatory Technical Restrictions

| Component | Mandatory Requirement | Implemented Technology | Compliance Status |
| :--- | :--- | :--- | :---: |
| Operating System | Fedora Server only | Fedora Server 44 (`CMSC191.vdi`) | Compliant |
| Web Server | Apache HTTP Server only | `httpd` (with `mod_rewrite`, `mod_headers`, `mod_proxy_fcgi`) | Compliant |
| Database Server | MariaDB only | MariaDB 11.8.8 + Galera 26.4.27 (see Manual 2) | Compliant |
| Application Runtime | PHP (native runtime) | PHP 8.5.10 + `php-fpm` | Compliant |
| Virtualization | Oracle VirtualBox (no container-only) | VirtualBox headless CLI (`VBoxManage`) on `overlord08` | Compliant |
| Web Architecture | Active-Passive HA | Keepalived 2.2.8 VRRP (`VI_DRUPAL`, `VRID 59`, `nopreempt`) | Compliant |

---

## 2. Selected FOSS Application and Software Requirements

### 2.1 Application Selection: Drupal 11.4.14
**Drupal 11.4.14** (Option 3, `https://www.drupal.org/`) is an enterprise-grade PHP content management system powering government, academic, and corporate portals. Drupal was selected because:
- **Native Database-Backed Sessions:** Drupal stores authenticated sessions in the MariaDB `sessions` table rather than local PHP disk files, making session persistence natively HA when paired with a MariaDB Galera cluster.
- **Full PHP 8.5 & MariaDB 11.8 Compatibility:** Drupal 11.4 officially supports PHP 8.3–8.5 and MariaDB 10.6+ (verified against Fedora 44's `php 8.5.10` and `mariadb-server 11.8.8`).
- **Deterministic Stateless Code + Isolated Mutable Assets:** All user uploads reside cleanly under `sites/default/files/`, simplifying active-master synchronization.

### 2.2 Verified Software & Lab Package Compatibility Matrix

| Software Component | Drupal 11.4 Requirement | Lab Repository Version (`10.0.9.18`) | Verification Command |
| :--- | :--- | :--- | :--- |
| Operating System | Linux (x86_64) | Fedora Server 44 (`7.2.5-200.fc44`) | `cat /etc/fedora-release` |
| Web Server | Apache 2.4+ (`mod_rewrite`) | `httpd` 2.4.x | `httpd -v` |
| PHP Runtime | PHP 8.3+ (8.5 supported) | `php` / `php-fpm` 8.5.10 | `php -v` |
| PHP Extensions | `pdo_mysql`, `gd`, `xml`, `mbstring`, `intl`, `zip`, `curl`, `opcache`, `json` | Fedora `php-*` 8.5 RPMs (`opcache` & `json` built into PHP 8.5 core) | `php -m` |
| Database Client | MariaDB 10.6+ | `mariadb` 11.8.8 | `mariadb --version` |
| HA VRRP Daemon | Keepalived | `keepalived` 2.2.8 | `keepalived -v` |
| Local DB Proxy | HAProxy | `haproxy` 3.0.31 | `haproxy -v` |
| Automation Engine | Ansible Core | `ansible-core` 2.20.7 (installed on `web1`) | `ansible --version` |

### 2.3 Documented Architectural Accommodations (Deviations Log)
1. **PHP 8.5 Core Built-in Extensions:** On Fedora 44 with PHP 8.5, `opcache` and `json` are compiled directly into core PHP rather than packaged as separate `php-opcache`/`php-json` RPMs. The installation procedure omits those defunct RPM names while explicitly tuning `opcache.*` directives in `/etc/php.d/99-drupal.ini`.
2. **Pre-Built Fedora Disk Cloning (`Dynamic Vectoring 01.2`):** Per lab policy, VMs are provisioned by cloning `/home/jlpena1/Downloads/CMSC191.vdi` using `VBoxManage clonemedium disk` rather than interactive ISO installation, followed by mandatory regeneration of `/etc/machine-id` and SSH host keys.
3. **Local HAProxy per Web Node:** Each web node hosts a lightweight local HAProxy instance on `127.0.0.1:3306` to route Drupal SQL queries to the 3-node Galera cluster without introducing an external load balancer SPOF or violating any technical restriction.

---

## 3. Proposed Active-Passive HA-Web Architecture

![Figure 1: Active-Passive HA-Web Architecture](../diagrams/01_ha_web_architecture.svg)

### 3.1 Component Roles
- **Floating VIP (`10.0.9.248/24`):** Stable client entry point advertised via VRRP (`VI_DRUPAL`, `virtual_router_id 59`) on the bridged ICS lab network (`enp0s3`).
- **`jlpena1_drupal_web1` (`jlpena1-web1`):** Initial ACTIVE MASTER (`priority 101`). Serves Drupal 11.4.14 via Apache + PHP-FPM 8.5, routes SQL via local HAProxy (`127.0.0.1:3306`), runs the Ansible control plane, hosts the off-node DB backup archive (`/var/backups/drupal-db/`), and pushes uploaded files to `web2` every 5 seconds while holding the VIP.
- **`jlpena1_drupal_web2` (`jlpena1-web2`):** Hot STANDBY BACKUP (`priority 100`). Runs an identical Apache + PHP-FPM 8.5 + Drupal 11.4.14 + local HAProxy stack. Claims `10.0.9.248/24` within `< 4 seconds` upon any L1/L2/L3 fault on `web1`.

### 3.2 End-to-End Request & Failover State Flow

![Figure 3: Full-Stack Request Flow and Failover State Machine](../diagrams/03_full_stack_request_flow.svg)

---

## 4. Virtual Machine Specifications

The VirtualBox hypervisor host `overlord08` (`10.0.9.8`) provides **12 CPU threads** (Intel Core i7-8700) and **15 GiB RAM**. Before launching the Final Mission cluster, all legacy Mission 04 VMs (`jlpena1_web`, `jlpena1_web2`, `jlpena1_db`) are powered off cleanly. The 5-node cluster allocates **10 GiB RAM / 7 vCPUs**, preserving 5 GiB RAM headroom for the host Linux kernel and VirtualBox VMM.

| VirtualBox VM Name | Guest Hostname | Tier / Role | RAM | vCPU | Disk (Thin VDI) | NIC 1 (Bridged `enp3s0`) | NIC 2 (Internal Network) |
| :--- | :--- | :--- | :---: | :---: | :---: | :--- | :--- |
| `jlpena1_drupal_web1` | `jlpena1-web1` | Primary Web (MASTER) + Ansible Control | 2048 MB | 2 | 50 GB (~4.4 GB actual) | `enp0s3` (DHCP + VIP) | `enp0s8` (`192.168.10.11/24`) |
| `jlpena1_drupal_web2` | `jlpena1-web2` | Standby Web (BACKUP) | 2048 MB | 2 | 50 GB (~4.4 GB actual) | `enp0s3` (DHCP) | `enp0s8` (`192.168.10.12/24`) |
| `jlpena1_drupal_db1` | `jlpena1-db1` | Galera Primary Seed (Manual 2) | 2048 MB | 1 | 50 GB (~4.4 GB actual) | Temporary → `none` | `enp0s8` (`192.168.10.21/24`) |
| `jlpena1_drupal_db2` | `jlpena1-db2` | Galera Node 2 (Manual 2) | 2048 MB | 1 | 50 GB (~4.4 GB actual) | Temporary → `none` | `enp0s8` (`192.168.10.22/24`) |
| `jlpena1_drupal_db3` | `jlpena1-db3` | Galera Node 3 + Backup Runner (Manual 2) | 2048 MB | 1 | 50 GB (~4.4 GB actual) | Temporary → `none` | `enp0s8` (`192.168.10.23/24`) |
| **Total Cluster** | **5 Nodes** | **HA-Web + Advanced HA-DB** | **10240 MB** | **7** | **~22 GB actual** | **2 Bridged + 1 VIP** | **5 Private (`192.168.10.0/24`)** |

---

## 5. Network Topology and IP Addressing

### 5.1 Dual-Plane Network Segregation
1. **ICS Bridged Client/Management Plane (`10.0.9.0/24`, Host `enp3s0` → Guest `enp0s3`):**
   - Carries client HTTP (`80/tcp`) to Floating VIP `10.0.9.248/24`, VRRP heartbeats (IP Protocol 112, multicast `224.0.0.18`, `VRID 59`), SSH management from `work01`, and local DNF repository traffic (`10.0.9.18`).
   - Completely isolated from Mission 04's `VRID 58` to eliminate VRRP collisions.
2. **Private Backend Plane (`drupal-private-jlpena1`, `192.168.10.0/24`, Guest `enp0s8`):**
   - Dedicated VirtualBox Internal Network distinct from Mission 04's `opencart-private-jlpena1` (`192.168.0.0/24`).
   - Carries HAProxy-to-Galera SQL (`3306/tcp`), Galera health probes (`9200/tcp`), Galera replication (`4567`/`4568`/`4444`), web-to-web `rsync` over SSH (`22/tcp`), Ansible control traffic, and `db3 → web1` off-node backup transfers.
   - Configured with `ipv4.never-default yes` so private traffic never hijacks the default route.

### 5.2 Complete IP & Port Matrix (Web Tier)

| Host / Entry Point | Bridged IP (`enp0s3`) | Private IP (`enp0s8`) | Listening Ports | Authorized Sources |
| :--- | :--- | :--- | :--- | :--- |
| Floating VIP (`VI_DRUPAL`) | `10.0.9.248/24` | N/A | `80/tcp` (HTTP) | `work01` / ICS Lab LAN |
| `jlpena1-web1` | `10.0.9.x/24` (DHCP) | `192.168.10.11/24` | `80/tcp`, `22/tcp`, `VRRP/112`, `127.0.0.1:3306`, `127.0.0.1:8404` | HTTP/SSH: LAN; VRRP: `web2`; `3306/8404`: loopback only |
| `jlpena1-web2` | `10.0.9.y/24` (DHCP) | `192.168.10.12/24` | `80/tcp`, `22/tcp`, `VRRP/112`, `127.0.0.1:3306`, `127.0.0.1:8404` | HTTP/SSH: LAN; VRRP: `web1`; `3306/8404`: loopback only |

---

## 6. Fedora Server 44 Installation and Initial Configuration

### Purpose
Provision the two web-tier VirtualBox VMs (`jlpena1_drupal_web1` and `jlpena1_drupal_web2`) from the golden Fedora Server 44 image, eliminate cloned identity collisions (hostnames, `/etc/machine-id`, SSH host keys), configure static private networking, and verify the local ICS DNF mirror (`10.0.9.18`).

### Prerequisites
- SSH access from `work01` to `overlord08` (`ssh jlpena1@10.0.9.8`).
- Golden disk present at `/home/jlpena1/Downloads/CMSC191.vdi`.
- Legacy Mission 04 VMs powered off (`VBoxManage list runningvms` returns empty).

### Procedure

#### Step 6.1 — Clone Disks and Create Web VMs on `overlord08` (Non-Root `jlpena1`)
Run the following commands for each web VM (`jlpena1_drupal_web1` and `jlpena1_drupal_web2`), or invoke `automation/host/01_provision_vms.sh`:

```bash
for VM in jlpena1_drupal_web1 jlpena1_drupal_web2; do
  mkdir -p "$HOME/VirtualBox VMs/$VM"
  VBoxManage clonemedium disk "$HOME/Downloads/CMSC191.vdi" \
    "$HOME/VirtualBox VMs/$VM/$VM.vdi" --format VDI
  VBoxManage createvm --name "$VM" --ostype Fedora_64 --register
  VBoxManage modifyvm "$VM" --memory 2048 --cpus 2 --vram 16 \
    --acpi on --ioapic on --paravirtprovider kvm --rtcuseutc on --audio-enabled off \
    --nic1 bridged --bridgeadapter1 enp3s0 --nictype1 82540EM \
    --nic2 intnet --intnet2 "drupal-private-jlpena1" --nictype2 82540EM
  VBoxManage storagectl "$VM" --name "SATA" --add sata --controller IntelAhci --portcount 2 --bootable on
  VBoxManage storageattach "$VM" --storagectl "SATA" --port 0 --device 0 \
    --type hdd --medium "$HOME/VirtualBox VMs/$VM/$VM.vdi"
  VBoxManage startvm "$VM" --type headless
done
```

Discover the DHCP bridged IPs after ~60 seconds:
```bash
VBoxManage guestproperty get "jlpena1_drupal_web1" "/VirtualBox/GuestInfo/Net/0/V4/IP"
VBoxManage guestproperty get "jlpena1_drupal_web2" "/VirtualBox/GuestInfo/Net/0/V4/IP"
```

#### Step 6.2 — Set Unique Identities, Static Private IPs, and `/etc/hosts` (Inside Each Web VM as `root`)
Connect via SSH (`ssh root@<bridged-ip>`) and run:

```bash
# On web1: use jlpena1-web1 and 192.168.10.11/24
# On web2: use jlpena1-web2 and 192.168.10.12/24
HOST_NAME="jlpena1-web1"       # change to jlpena1-web2 on web2
PRIV_CIDR="192.168.10.11/24"   # change to 192.168.10.12/24 on web2

hostnamectl set-hostname "$HOST_NAME"

# Regenerate unique machine-id and SSH host keys (critical after disk cloning)
truncate -s 0 /etc/machine-id
systemd-machine-id-setup
rm -v /etc/ssh/ssh_host_*_key*
ssh-keygen -A
systemctl restart sshd

# Configure static private NIC (enp0s8) without stealing default route (modify auto-created profile if present)
CONN_NAME="$(nmcli -t -f NAME,DEVICE connection show | awk -F: '$2=="enp0s8"{print $1; exit}')"
if [[ -n "$CONN_NAME" ]]; then
  nmcli connection modify "$CONN_NAME" ipv4.method manual ipv4.addresses "$PRIV_CIDR" ipv4.never-default yes autoconnect yes
  nmcli connection up "$CONN_NAME"
else
  nmcli connection add type ethernet ifname enp0s8 con-name drupal-private \
    ipv4.method manual ipv4.addresses "$PRIV_CIDR" ipv4.never-default yes autoconnect yes
  nmcli connection up drupal-private
fi

# Populate /etc/hosts for deterministic private name resolution
cat <<'EOF' >> /etc/hosts
192.168.10.11 jlpena1-web1
192.168.10.12 jlpena1-web2
192.168.10.21 jlpena1-db1
192.168.10.22 jlpena1-db2
192.168.10.23 jlpena1-db3
EOF

# Exchange root SSH keys between web1 and web2 (required for Section 10 rsync & failover switchback)
ssh-keygen -t ed25519 -N "" -f /root/.ssh/id_ed25519
# On web1: ssh-copy-id root@192.168.10.12
# On web2: ssh-copy-id root@192.168.10.11

# Verify local ICS DNF mirror (10.0.9.18) and refresh metadata
dnf clean all && dnf makecache && dnf repolist
```

### Expected Result
- Both VMs appear in `VBoxManage list runningvms`.
- `hostnamectl` shows `Static hostname: jlpena1-web1` and `jlpena1-web2`.
- `cat /etc/machine-id` outputs two distinct 32-character hex strings.
- `ip -br addr` displays `enp0s3` (`10.0.9.x/24`) and `enp0s8` (`192.168.10.11/24` or `.12/24`).
- `ip route` keeps `default via 10.0.9.x dev enp0s3` (no default route on `enp0s8`).

### Explanation
Cloning a VDI duplicates `/etc/machine-id` and `/etc/ssh/ssh_host_*`. Duplicate machine IDs cause DHCP client-ID collisions and corrupted journal aggregation; duplicate SSH host keys break MITM detection. Using RFC-1123 hyphenated hostnames (`jlpena1-web1`) avoids Fedora `hostnamectl` silently stripping underscores. Setting `ipv4.never-default yes` guarantees internal traffic stays on `enp0s8` while lab/mirror traffic uses `enp0s3`.

### Verification
```bash
hostnamectl --static
cat /etc/machine-id
ip -br addr
ip route get 192.168.10.12
ping -c 3 jlpena1-web2
getenforce   # Must output: Enforcing
```

### Troubleshooting
- **`VBoxManage guestproperty get` returns `No value set!`:** Wait another 30–60s for `vboxservice.service` inside Fedora to finish booting; confirm `NIC 1` is bridged to `enp3s0`.
- **Existing auto-created `Wired connection 2` conflicts with `drupal-private`:** Run `nmcli connection show`, locate the profile bound to `enp0s8`, and modify it with `nmcli connection modify "<profile>" ipv4.method manual ipv4.addresses 192.168.10.11/24 ipv4.never-default yes && nmcli connection up "<profile>"`.

---

## 7. Apache HTTP Server (`httpd`) Installation and Configuration

### Purpose
Install Apache HTTP Server (`httpd`) on both `jlpena1-web1` and `jlpena1-web2` and configure an identical VirtualHost supporting Drupal 11.4.14 clean URLs (`mod_rewrite`), security file guards, and an `X-HA-Web-Node` response header for unambiguous failover proof.

### Prerequisites
- Section 6 complete; local DNF mirror `10.0.9.18` reachable.

### Procedure
Execute on **both** `jlpena1-web1` and `jlpena1-web2` as `root`:

```bash
dnf -y install httpd
mkdir -p /var/www/drupal

cat <<EOF > /etc/httpd/conf.d/drupal.conf
<VirtualHost *:80>
    ServerName 10.0.9.248
    ServerAlias $(hostname) localhost

    DocumentRoot /var/www/drupal

    <Directory /var/www/drupal>
        Options FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    <FilesMatch "\.(engine|inc|install|make|module|profile|po|sh|.*sql|theme|twig|tpl(\.php)?|xtmpl|yml)(~|\.sw[op]|\.bak|\.orig|\.save)?$|^(\.(?!well-known).*|Entries.*|Repository|Root|Tag|Template|composer\.(json|lock)|web\.config)$|^#.*#$|\.php(~|\.sw[op]|\.bak|\.orig|\.save)$">
        Require all denied
    </FilesMatch>

    # Diagnostic header proving which active web node served each VIP request
    Header always set X-HA-Web-Node "$(hostname)"

    ErrorLog /var/log/httpd/drupal_error.log
    CustomLog /var/log/httpd/drupal_access.log combined
</VirtualHost>
EOF

httpd -t
systemctl enable --now httpd
```

### Expected Result
- `httpd -t` outputs `Syntax OK`.
- `systemctl is-active httpd` outputs `active`.
- `ss -tlnp | grep :80` shows `httpd` listening on `*:80`.

### Explanation
Drupal 11 requires Apache's `.htaccess` rewrite rules (`AllowOverride All`) for clean URL routing (e.g., `/user/login`, `/node/1`). The `FilesMatch` stanza blocks direct downloads of `.yml`, `.sql`, `.inc`, or backup files. Injecting `X-HA-Web-Node` via `mod_headers` allows an engineer or grader using `curl -I http://10.0.9.248/` or browser DevTools to prove visually which node served the request before and after failover without altering Drupal's rendered HTML.

### Verification
```bash
httpd -t
httpd -M | grep -E 'rewrite|headers|proxy_fcgi'
systemctl is-active httpd
ss -tlnp | grep :80
```

### Troubleshooting
- **HTTP 403 Forbidden:** Confirm `DocumentRoot /var/www/drupal` exists, is owned by `apache:apache`, and has SELinux context `httpd_sys_content_t` (`restorecon -Rv /var/www/drupal`).
- **Clean URLs return HTTP 404:** Verify `AllowOverride All` is inside `<Directory /var/www/drupal>` and `mod_rewrite` is loaded (`httpd -M | grep rewrite`).

---

## 8. Application Runtime (PHP 8.5) and Dependency Installation

### Purpose
Install PHP 8.5 (`php-fpm`) and every PHP extension required by Drupal 11.4.14 on both web nodes, apply production-grade memory and OPcache tuning, and verify Apache-to-PHP-FPM integration.

### Prerequisites
- Section 7 complete (`httpd` installed).

### Procedure
Execute on **both** `jlpena1-web1` and `jlpena1-web2` as `root`:

```bash
dnf -y install php php-cli php-common php-fpm php-mysqlnd php-pdo \
  php-gd php-xml php-mbstring php-intl php-zip php-curl \
  mariadb rsync tar gzip curl policycoreutils-python-utils

cat <<'EOF' > /etc/php.d/99-drupal.ini
; Drupal 11.4.14 Runtime & OPcache Tuning (PHP 8.5)
memory_limit = 256M
upload_max_filesize = 32M
post_max_size = 32M
max_execution_time = 120
date.timezone = Asia/Manila
opcache.enable = 1
opcache.memory_consumption = 128
opcache.interned_strings_buffer = 16
opcache.max_accelerated_files = 10000
opcache.revalidate_freq = 2
EOF

systemctl enable --now php-fpm
systemctl restart httpd
```

### Expected Result
- `php -v` reports `PHP 8.5.10`.
- `php -m` lists `curl`, `gd`, `intl`, `json`, `mbstring`, `mysqli`, `PDO`, `pdo_mysql`, `xml`, `Zend OPcache`, and `zip`.
- `systemctl is-active php-fpm` outputs `active`.

### Explanation
Fedora Server 44 pairs Apache's `event` MPM with `php-fpm` over Unix domain socket (`/run/php-fpm/www.sock`) via `/etc/httpd/conf.d/php.conf`. Increasing `memory_limit` to `256M` prevents PHP out-of-memory fatals during Drupal 11 module installation and cache rebuilds, while OPcache cuts dynamic page render latency by >60% so local health checks remain well below their 2-second timeout.

### Verification
```bash
php -v
php -m | grep -iE '^(curl|gd|intl|json|mbstring|pdo_mysql|xml|zip|zend opcache)$'
php -i | grep -E '^(memory_limit|upload_max_filesize|opcache.enable) =>'
systemctl is-active php-fpm httpd
```

### Troubleshooting
- **Browser downloads raw `.php` source:** Confirm `php-fpm` is active (`systemctl status php-fpm`) and `/etc/httpd/conf.d/php.conf` exists; restart `httpd`.
- **Drupal installer reports missing extension (e.g., `intl` or `gd`):** Install the missing `php-<ext>` RPM and run `systemctl restart php-fpm`.

---

## 9. Drupal 11.4.14 Installation and Configuration

### Purpose
Deploy identical Drupal 11.4.14 codebases on `jlpena1-web1` and `jlpena1-web2`, bind both nodes to their local HAProxy MariaDB endpoint (`127.0.0.1:3306`), configure an identical cryptographic `hash_salt` and `trusted_host_patterns`, and run the initial Drupal installation once against the shared Galera database.

### Prerequisites
- Sections 7–8 complete on both web nodes.
- Manual 2 completed through Section 9 (3-node Galera cluster operational and local HAProxy running on `127.0.0.1:3306` on both web nodes).
- `drupal-11.4.14.tar.gz` staged at `/root/drupal-11.4.14.tar.gz` on both web nodes (downloaded from `https://ftp.drupal.org/files/projects/drupal-11.4.14.tar.gz` or copied via SCP from `work01`).

### Procedure

#### Step 9.1 — Extract Drupal 11.4.14 and Prepare Directories (Both `web1` and `web2`)
```bash
mkdir -p /var/www/drupal /var/www/drupal-private /var/www/drupal-config/sync
tar -xzf /root/drupal-11.4.14.tar.gz --strip-components=1 -C /var/www/drupal

mkdir -p /var/www/drupal/sites/default/files
cp /var/www/drupal/sites/default/default.settings.php /var/www/drupal/sites/default/settings.php
```

#### Step 9.2 — Deploy Identical `settings.local.php` (Both `web1` and `web2`)
Generate a single 64-character random hex `HASH_SALT` on `web1` (`openssl rand -hex 32`) and use that **exact same value** on both `web1` and `web2`:

```bash
cat <<'EOF' > /var/www/drupal/sites/default/settings.local.php
<?php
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

// MUST be identical across web1 and web2 for session & CSRF continuity
$settings['hash_salt'] = '<SHARED_64CHAR_HEX_HASH_SALT>';

$settings['trusted_host_patterns'] = [
  '^10\.0\.9\.248$',
  '^127\.0\.0\.1$',
  '^localhost$',
  '^10\.0\.9\.\d+$',
];

$settings['file_private_path'] = '/var/www/drupal-private';
$settings['config_sync_directory'] = '/var/www/drupal-config/sync';
EOF

cat <<'EOF' >> /var/www/drupal/sites/default/settings.php

if (file_exists($app_root . '/' . $site_path . '/settings.local.php')) {
  include $app_root . '/' . $site_path . '/settings.local.php';
}
EOF
```

#### Step 9.3 — Apply Least-Privilege Ownership, Permissions, and SELinux Labels (Both `web1` and `web2`)
```bash
chown -R apache:apache /var/www/drupal /var/www/drupal-private /var/www/drupal-config
find /var/www/drupal -type d -exec chmod 755 {} \;
find /var/www/drupal -type f -exec chmod 644 {} \;
chmod 775 /var/www/drupal/sites/default/files /var/www/drupal-private /var/www/drupal-config/sync
chmod 640 /var/www/drupal/sites/default/settings.local.php

semanage fcontext -a -t httpd_sys_rw_content_t "/var/www/drupal/sites/default/files(/.*)?"
semanage fcontext -a -t httpd_sys_rw_content_t "/var/www/drupal-private(/.*)?"
semanage fcontext -a -t httpd_sys_rw_content_t "/var/www/drupal-config/sync(/.*)?"
semanage fcontext -a -t httpd_sys_rw_content_t "/var/www/drupal/sites/default/settings\.php"
restorecon -Rv /var/www/drupal /var/www/drupal-private /var/www/drupal-config
```

#### Step 9.4 — Complete Web Installer Once via Floating VIP (`http://10.0.9.248/core/install.php`)
1. From `work01`'s browser, navigate to `http://10.0.9.248/core/install.php`.
2. Choose **English** → **Standard** installation profile.
3. Confirm all **Verify Requirements** checks pass with zero errors (PHP 8.5, extensions, writable `sites/default/files`).
4. Because `settings.local.php` already supplies `$databases['default']['default']`, Drupal connects directly through `127.0.0.1:3306` → HAProxy → Galera `db1` and initializes all ~70 Drupal tables (synchronously replicated to `db2` and `db3`!).
5. Configure Site Name (`CMSC 191 Enterprise Portal`), Site Email (`jlpena1@up.edu.ph`), Admin Username (`jlpena1`), and a strong password (never recorded in plain text).
6. After installation completes, harden `settings.php` permissions on both nodes (`chmod 444 /var/www/drupal/sites/default/settings.php` and `chmod 555 /var/www/drupal/sites/default`).

### Expected Result
- Navigating to `http://10.0.9.248/` renders the live Drupal 11.4.14 front page.
- Navigating to `/admin/reports/status` reports **zero errors** (Trusted Host Settings enabled, Transaction Isolation `READ COMMITTED`, PHP 8.5, MariaDB 11.8.8).
- Accessing `web2`'s direct bridged IP (`http://<web2-bridged-ip>/`) immediately renders the exact same site because both nodes share the same Galera database and `hash_salt`.

### Explanation
Drupal uses `$settings['hash_salt']` to sign session identifiers, password reset tokens, and CSRF form tokens; mismatched salts between `web1` and `web2` would silently invalidate active logins upon VIP failover. Pointing `$databases` to `127.0.0.1:3306` decouples Drupal from individual database IPs so DB failover is completely transparent to PHP.

### Verification
```bash
curl -sS -I http://10.0.9.248/user/login | grep -E "HTTP/|X-HA-Web-Node"
mariadb -h 127.0.0.1 -P 3306 -u drupal -p -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='drupal';"
```

### Troubleshooting
- **"Trusted Host Settings not enabled" warning:** Verify `settings.php` appends the `include ... settings.local.php` block and `10\.0\.9\.248` is escaped properly.
- **Database connection refused during installer:** Verify `systemctl is-active haproxy` and `getsebool httpd_can_network_connect_db` (`on`).

---

## 10. Deployment and Synchronization of Application Files

### Purpose
Ensure that files uploaded through Drupal (images, attachments, media stored under `/var/www/drupal/sites/default/files/`) are continuously synchronized from the active web node to the standby web node without creating a database-coupled single point of failure.

### Prerequisites
- Passwordless root SSH keys exchanged over `enp0s8` between `jlpena1-web1` (`192.168.10.11`) and `jlpena1-web2` (`192.168.10.12`).
- `rsync` installed on both web nodes.

### Architectural Rationale: Why Active-Master `rsync` Instead of NFS on a Database Node
In Mission 04, NFS was co-located on the single database VM (`work04`). In an enterprise HA-Web + HA-DB cluster, co-locating NFS on a database node (`db1`) is an **anti-pattern**: killing `db1` to test HA-DB failover would hang Linux NFS client mounts (`D`-state uninterruptible sleep) on both web servers, crashing the web tier even though Galera seamlessly failed over to `db2`!

Using **VIP-gated active-master SSH `rsync`** over `enp0s8`:
- Keeps the web tier and database tier **failure-domain independent**.
- Prevents **reverse-overwrite corruption**: only the node currently holding `10.0.9.248` pushes `rsync --delete` to its peer. When `web1` recovers after an outage, `web2` (still MASTER under `nopreempt`) automatically pushes any uploads created during the outage back to `web1` within 5 seconds.
- Excludes local compiled Twig PHP caches (`--exclude='php/' --exclude='css/' --exclude='js/'`) so each node maintains clean local compiled bytecode.

### Procedure
Deploy `/usr/local/bin/sync_drupal_files.sh` and its 5-second systemd timer on **both** `web1` (with `PEER_IP="192.168.10.12"`) and `web2` (with `PEER_IP="192.168.10.11"`):

```bash
cat <<'EOF' > /usr/local/bin/sync_drupal_files.sh
#!/usr/bin/env bash
set -euo pipefail

VIP="10.0.9.248"
BRIDGED_IF="enp0s3"
PEER_IP="192.168.10.12"   # Use 192.168.10.11 on jlpena1-web2
SRC_DIR="/var/www/drupal/sites/default/files/"
DST_DIR="/var/www/drupal/sites/default/files/"
MODE="${1:-timer}"
STATE="${2:-}"

exec 9>/run/drupal-files-sync.lock
/usr/bin/flock -n 9 || exit 0

if [[ "$MODE" == "--notify" ]]; then
  /usr/bin/logger -t drupal-files-sync "Keepalived transition -> ${STATE} on $(hostname)"
  [[ "$STATE" != "master" ]] && exit 0
fi

# Gate: ONLY the active VIP holder pushes changes
if ! /usr/sbin/ip -4 addr show dev "$BRIDGED_IF" | /usr/bin/grep -q "${VIP}/"; then
  exit 0
fi

CHANGES="$(/usr/bin/rsync -az --delete --itemize-changes --chown=apache:apache \
  --exclude='php/' --exclude='css/' --exclude='js/' \
  -e "/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no" \
  "$SRC_DIR" "root@${PEER_IP}:${DST_DIR}" 2>&1)" || {
  /usr/bin/logger -t drupal-files-sync "WARN: rsync to ${PEER_IP} failed; retrying next tick."
  exit 0
}

if [[ -n "$CHANGES" ]]; then
  /usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=no "root@${PEER_IP}" \
    "/usr/sbin/restorecon -RF /var/www/drupal/sites/default/files" >/dev/null 2>&1 || true
fi
EOF
chmod 0755 /usr/local/bin/sync_drupal_files.sh

cat <<'EOF' > /etc/systemd/system/drupal-files-sync.service
[Unit]
Description=Active-Master Drupal Uploaded Files Synchronizer (SSH rsync)
After=network-online.target keepalived.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/sync_drupal_files.sh
Nice=10
EOF

cat <<'EOF' > /etc/systemd/system/drupal-files-sync.timer
[Unit]
Description=Run Active-Master Drupal File Sync every 5 seconds

[Timer]
OnBootSec=15s
OnUnitActiveSec=5s
AccuracySec=1s
Unit=drupal-files-sync.service

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now drupal-files-sync.timer
```

### Expected Result
- `systemctl list-timers drupal-files-sync.timer` shows the timer firing every 5 seconds.
- Creating a test file in `/var/www/drupal/sites/default/files/` on the active MASTER appears on the standby node within `≤ 5 seconds` with `apache:apache` ownership and `httpd_sys_rw_content_t` SELinux label.

### Explanation
Running `chown` and `restorecon` on the destination after `rsync` guarantees newly synchronized images are immediately readable by Apache under SELinux `Enforcing` when failover occurs.

### Verification
```bash
# On active MASTER (web1):
echo "sync-test-$(date +%s)" > /var/www/drupal/sites/default/files/ha_sync_probe.txt
sleep 6
# Check on standby (web2):
ssh root@192.168.10.12 "cat /var/www/drupal/sites/default/files/ha_sync_probe.txt && ls -Z /var/www/drupal/sites/default/files/ha_sync_probe.txt"
rm -f /var/www/drupal/sites/default/files/ha_sync_probe.txt
```

### Troubleshooting
- **Files do not replicate:** Check `journalctl -t drupal-files-sync -n 20` and verify passwordless SSH (`ssh -o BatchMode=yes root@192.168.10.12 hostname`).
- **403 on synced image after failover:** Run `ls -Z /var/www/drupal/sites/default/files/` on `web2`; confirm `httpd_sys_rw_content_t`.

---

## 11. Session and Application-State Handling

### 11.1 Explicit Local vs. External Application State Matrix

Moving a Virtual IP (`10.0.9.248`) only redirects TCP packets—it **never** transfers in-memory PHP state, local session files, or local disk uploads. Every stateful artifact in Drupal 11.4.14 is explicitly classified and made resilient below:

| State Category | Storage Location | Local or External? | HA Continuity Mechanism |
| :--- | :--- | :---: | :--- |
| Authenticated User Sessions (`SESS*`) | MariaDB Galera `drupal.sessions` table | **External (Shared)** | Synchronously replicated across `db1`/`db2`/`db3`; valid on both `web1` & `web2` via identical `hash_salt` |
| Published Content, Users, Roles, Menus, Config | MariaDB Galera `drupal.*` tables | **External (Shared)** | Synchronous Galera certification; zero lag between nodes |
| Uploaded Media & Attachments | `/var/www/drupal/sites/default/files/` | **Local (Replicated)** | VIP-gated SSH `rsync` every 5s + Keepalived `notify_master` hook |
| Compiled Twig & CSS/JS Aggregates | `sites/default/files/{php,css,js}/` | **Local (Ephemeral)** | Intentionally excluded from `rsync`; auto-regenerated per node on demand |
| PHP OPcache Bytecode | Local `php-fpm` shared memory | **Local (Ephemeral)** | Rebuilt transparently on standby node from identical codebase |

### 11.2 Verification of Database-Backed Sessions
Confirm active authenticated sessions live in MariaDB Galera (not local `/var/lib/php/session`):
```bash
mariadb -h 127.0.0.1 -P 3306 -u drupal -p -e "SELECT uid, hostname, FROM_UNIXTIME(timestamp) AS last_seen FROM drupal.sessions;"
```
A logged-in administrator on `http://10.0.9.248/` remains authenticated across a `web1 → web2` failover without re-entering credentials because `web2` reads the exact same `sessions` row from Galera and validates the session cookie using the identical `$settings['hash_salt']`.

---

## 12. Active-Passive HA Configuration (Keepalived 2.2.8)

### Purpose
Install and configure Keepalived 2.2.8 on `jlpena1-web1` and `jlpena1-web2` to provide VRRP-coordinated Active-Passive failover for Drupal.

### Prerequisites
- Sections 6–10 complete on both web nodes.
- `/usr/local/bin/check_drupal.sh` deployed (Section 14).

### Procedure
Install Keepalived on **both** `web1` and `web2`:
```bash
dnf -y install keepalived
```

Deploy `/etc/keepalived/keepalived.conf` on **`jlpena1-web1`** (`priority 101`) and **`jlpena1-web2`** (`priority 100` — identical except `router_id` and `priority`):

```conf
global_defs {
    router_id jlpena1-web1           # Change to jlpena1-web2 on web2
    enable_script_security
    script_user root
    vrrp_garp_master_refresh 60
}

vrrp_script chk_drupal {
    script "/usr/local/bin/check_drupal.sh"
    interval 2
    timeout 2
    weight -20
    fall 2
    rise 2
}

vrrp_instance VI_DRUPAL {
    state BACKUP                     # Both nodes start BACKUP so nopreempt is honored
    nopreempt                        # Deliberate non-preemptive failback policy
    interface enp0s3
    virtual_router_id 59             # Distinct from Mission 04's VRID 58
    priority 101                     # 101 on web1; 100 on web2
    advert_int 1

    authentication {
        auth_type PASS
        auth_pass <8CHAR_VRRP_SECRET>
    }

    virtual_ipaddress {
        10.0.9.248/24 dev enp0s3
    }

    track_script {
        chk_drupal
    }

    notify_master "/usr/local/bin/sync_drupal_files.sh --notify master"
    notify_backup "/usr/local/bin/sync_drupal_files.sh --notify backup"
    notify_fault  "/usr/local/bin/sync_drupal_files.sh --notify fault"
}
```

Validate syntax and start Keepalived (after firewall/SELinux rules in Section 15):
```bash
keepalived -t -f /etc/keepalived/keepalived.conf
systemctl enable --now keepalived
```

### Expected Result
- `keepalived -t` exits `0` with no configuration errors.
- Within 3–4 seconds of boot, `jlpena1-web1` (priority `101 > 100`) wins the VRRP election and logs `Entering MASTER STATE`; `jlpena1-web2` logs `Entering BACKUP STATE`.

### Explanation
Using `state BACKUP` + `nopreempt` on both nodes is the RFC-3768-compliant Keepalived pattern: during initial cold start, the higher-priority node (`web1`, `101`) deterministically wins MASTER, while after an outage recovery it will **not** abruptly rip the VIP away from `web2`.

### Verification
```bash
systemctl is-active keepalived
journalctl -u keepalived -n 20 --no-pager
```

### Troubleshooting
- **Both nodes claim `MASTER` (Split-VIP):** Firewalld is blocking VRRP (IP protocol 112). Confirm `firewall-cmd --list-protocols` includes `vrrp` on both nodes and both VMs share the same bridged NIC (`enp3s0`).
- **Keepalived ignores `check_drupal.sh`:** Verify `/usr/local/bin/check_drupal.sh` is executable (`0755`), owned by `root`, and has no SELinux AVC denials (`ausearch -m avc -ts recent`).

---

## 13. Virtual IP Configuration

### Purpose
Bind and verify the floating service IP `10.0.9.248/24` on the active web node's `enp0s3` interface with Gratuitous ARP refresh so client ARP caches update instantaneously on failover.

### Prerequisites
- Section 12 and Section 15 (firewall/SELinux) complete.

### Procedure
VIP `10.0.9.248/24` is managed dynamically by Keepalived inside `virtual_ipaddress { 10.0.9.248/24 dev enp0s3 }` and MUST NOT be statically assigned in `nmcli` (static assignment would cause IP address conflicts). Inspect active VIP ownership:

```bash
# Run on BOTH web1 and web2
ip -4 addr show dev enp0s3
```

### Expected Result
- **On `jlpena1-web1` (MASTER):** Shows both its DHCP IP (`10.0.9.x/24`) AND `inet 10.0.9.248/24 scope global secondary enp0s3`.
- **On `jlpena1-web2` (BACKUP):** Shows ONLY its DHCP IP (`10.0.9.y/24`)—no `10.0.9.248`.

### Explanation
Keepalived emits Gratuitous ARP (GARP) frames immediately upon entering `MASTER` state (and refreshes every 60s via `vrrp_garp_master_refresh 60`), updating the ICS lab switch CAM table and `work01`'s ARP cache within milliseconds so browsers reconnect seamlessly to the same URL `http://10.0.9.248/`.

### Verification
```bash
# From work01:
ping -c 3 10.0.9.248
ip neigh show 10.0.9.248
curl -sS -I http://10.0.9.248/user/login | grep -E "HTTP/|X-HA-Web-Node"
```

### Troubleshooting
- **VIP unreachable from `work01`:** Verify `ip -4 addr show dev enp0s3` on `web1` contains `10.0.9.248/24` and run `arping -c 3 -U -I enp0s3 10.0.9.248` to test GARP visibility.

---

## 14. Health Checks and Failover Policies

### Purpose
Implement SELinux-safe three-layer health monitoring (`/usr/local/bin/check_drupal.sh`) and establish an explicit, technically justified failover and failback policy.

### 14.1 Three-Layer Failure Detection Architecture

| Failure Layer | Fault Example | Detection Mechanism | Failover Trigger & Timing |
| :--- | :--- | :--- | :--- |
| **Layer 1: VM / Host / Network Crash** | `VBoxManage controlvm jlpena1_drupal_web1 poweroff`, kernel panic, NIC down | VRRP advertisement timeout (`3 × advert_int + skew`) | `web2` stops hearing VRRP (`advert_int 1`) and promotes to MASTER in `~3.6s` |
| **Layer 2: Web / Runtime Daemon Failure** | `systemctl stop httpd` or `systemctl stop php-fpm` | `/usr/bin/pidof httpd` & `/usr/bin/pidof php-fpm` inside `check_drupal.sh` | 2 consecutive failures (`fall 2 × interval 2s = 4s`) → weight `-20` drops `web1` priority `101 → 81 < 100` → `web2` takes VIP |
| **Layer 3: Application-Level Failure** | Broken Drupal PHP code, HTTP 500, fatal DB bootstrap error while `httpd` stays UP | `curl -sS --max-time 2 http://127.0.0.1/user/login` checking HTTP `200` + absence of Drupal fatal error banner | Same `fall 2 × 2s = 4s` → `web1` priority `101 → 81` → `web2` takes VIP |

### 14.2 Preemptive vs. Non-Preemptive (`nopreempt`) Failback Policy Analysis

| Criterion | Preemptive (Default Keepalived) | **Non-Preemptive (`nopreempt`) — IMPLEMENTED** |
| :--- | :--- | :--- |
| Behavior when `web1` returns | `web1` immediately reclaims VIP (`101 > 100`) | `web2` retains VIP; `web1` joins cleanly as hot BACKUP |
| Risk of VIP flapping | High (a crash-looping `web1` causes repeated outages) | **Zero** — VIP moves only when the active node fails |
| Outage-window file uploads | Risk of losing uploads made on `web2` before `rsync` completes | **Protected** — `web2` stays MASTER and pushes all new uploads to `web1` within 5s |
| Planned maintenance switchback | Automatic (uncontrolled) | Controlled single command (`systemctl restart keepalived` on `web2`) during low traffic |

### Procedure
Deploy `/usr/local/bin/check_drupal.sh` on **both** `jlpena1-web1` and `jlpena1-web2`:

```bash
cat <<'EOF' > /usr/local/bin/check_drupal.sh
#!/usr/bin/env bash
set -u

# Layer 2: Daemon liveness (SELinux-safe: avoids systemctl/D-Bus AVC denials)
/usr/bin/pidof httpd   >/dev/null 2>&1 || exit 1
/usr/bin/pidof php-fpm >/dev/null 2>&1 || exit 1

# Layer 3: Full Drupal 11.4.14 HTTP + PHP + Galera DB bootstrap check (in-memory, no temp file)
RESP="$(/usr/bin/curl -sS --max-time 2 -w $'\n%{http_code}' \
  -H "Host: 10.0.9.248" "http://127.0.0.1/user/login" 2>/dev/null || true)"
HTTP_CODE="${RESP##*$'\n'}"
BODY="${RESP%$'\n'*}"

[[ "${HTTP_CODE}" == "200" ]] || exit 1

if /usr/bin/grep -qiE "The website encountered an unexpected error|Drupal\\\\Core\\\\Database" <<<"${BODY}"; then
  exit 1
fi

exit 0
EOF
chmod 0755 /usr/local/bin/check_drupal.sh
```

### Expected Result
Running `/usr/local/bin/check_drupal.sh; echo $?` returns `0` when Drupal is healthy and `1` immediately if `httpd` stops, `php-fpm` stops, or Drupal returns HTTP 500.

### Explanation
Invoking `systemctl is-active` inside Keepalived's `keepalived_t` SELinux domain triggers D-Bus AVC denials on Fedora 44. Using `/usr/bin/pidof` and `/usr/bin/curl` (paired with `setsebool -P keepalived_connect_any 1`) executes cleanly under `SELinux = Enforcing`.

### Verification
```bash
/usr/local/bin/check_drupal.sh && echo "HEALTHY (exit 0)" || echo "UNHEALTHY (exit 1)"
```

### Troubleshooting
- **Script returns `1` manually:** Run `curl -v -H "Host: 10.0.9.248" http://127.0.0.1/user/login` to inspect HTTP status code and response body.
- **Script passes manually but fails under Keepalived:** Check `ausearch -m avc -ts recent`; apply `semanage fcontext -a -t keepalived_unconfined_script_exec_t /usr/local/bin/check_drupal.sh && restorecon -v /usr/local/bin/check_drupal.sh`.

---

## 15. Firewall and Security Configuration

### Purpose
Harden both web nodes using Fedora `firewalld` and `SELinux = Enforcing` so only authorized client, VRRP, and private backend traffic is permitted.

### Prerequisites
- `firewalld` active and `policycoreutils-python-utils` installed on both web nodes.

### Procedure
Execute on **both** `jlpena1-web1` and `jlpena1-web2` as `root`:

```bash
# 1. Enable firewalld and allow HTTP (80/tcp), SSH (22/tcp), and VRRP (IP proto 112)
systemctl enable --now firewalld
firewall-cmd --permanent --add-service=http
firewall-cmd --permanent --add-protocol=vrrp
firewall-cmd --reload

# 2. SELinux booleans (NEVER disable SELinux!)
setsebool -P httpd_can_network_connect_db 1
setsebool -P httpd_can_network_connect 1
setsebool -P haproxy_connect_any 1
setsebool -P keepalived_connect_any 1

# 3. Label Keepalived helper scripts cleanly
semanage fcontext -a -t keepalived_unconfined_script_exec_t "/usr/local/bin/check_drupal\.sh" 2>/dev/null || true
semanage fcontext -a -t keepalived_unconfined_script_exec_t "/usr/local/bin/sync_drupal_files\.sh" 2>/dev/null || true
restorecon -v /usr/local/bin/check_drupal.sh /usr/local/bin/sync_drupal_files.sh
```

### Expected Result
- `firewall-cmd --list-services` includes `http ssh`.
- `firewall-cmd --list-protocols` outputs `vrrp`.
- `getenforce` outputs `Enforcing`.
- `ss -tlnp` confirms HAProxy ports `3306` and `8404` bind **strictly** to `127.0.0.1` (never exposed to `10.0.9.0/24`).

### Explanation
- `httpd_can_network_connect_db 1` permits Apache/PHP-FPM to connect via TCP to `127.0.0.1:3306`.
- `haproxy_connect_any 1` permits HAProxy to bind port `3306` (`mysqld_port_t`) and probe port `9200` on `192.168.10.21–23`.
- `keepalived_connect_any 1` permits Keepalived's `check_drupal.sh` to execute `curl http://127.0.0.1/user/login`.

### Verification
```bash
getenforce
firewall-cmd --list-all
getsebool httpd_can_network_connect_db httpd_can_network_connect haproxy_connect_any keepalived_connect_any
ausearch -m avc -ts recent 2>/dev/null | tail -n 10
```

### Troubleshooting
- **HAProxy fails to start with `cannot bind socket [127.0.0.1:3306]`:** Verify `getsebool haproxy_connect_any` is `on` and no local `mariadb` daemon is running on the web node (`systemctl disable --now mariadb`).

---

## 16. Testing and Validation Procedures

### Purpose
Verify steady-state operation across all HA-Web layers before injecting faults.

### Prerequisites
- Sections 6–15 and Companion Manual 2 complete.

### Procedure & Verification Commands
1. **Run Automated Audit Playbook (on `web1`):**
   ```bash
   cd /root/cmsc191-automation/ansible
   ansible-playbook -e @/root/secrets.yml playbooks/04_verify_cluster.yml
   ```
2. **Verify VIP & Active Header (from `work01`):**
   ```bash
   curl -sS -I http://10.0.9.248/user/login | grep -E "HTTP/|X-HA-Web-Node"
   # Expected: HTTP/1.1 200 OK  |  X-HA-Web-Node: jlpena1-web1
   ```
3. **Create Authenticated Session + Content + Image Upload (from `work01` browser):**
   - Log in at `http://10.0.9.248/user/login` as `jlpena1`.
   - Create an Article titled **"HA Continuity Verification Article"** and attach an image (`test-banner.png`).
   - Confirm the image file replicates to `web2` within 5 seconds:
     ```bash
     ssh root@192.168.10.12 "find /var/www/drupal/sites/default/files -name '*.png' -ls"
     ```
4. **Confirm Session Row in Galera:**
   ```bash
   mariadb -h 127.0.0.1 -P 3306 -u drupal -p -e "SELECT COUNT(*) AS active_sessions FROM drupal.sessions;"
   ```

---

## 17. Failure Simulation and Recovery Procedures

All drills can be executed manually (below) or via `automation/scripts/fail_drill_helper.sh` on `jlpena1-web1`. Keep a browser tab open and logged into `http://10.0.9.248/` on `work01` throughout every drill.

### Drill 17.1 — Layer 2 Failure: Apache (`httpd`) Daemon Stop
- **Purpose:** Prove Keepalived detects web-daemon failure while the VM stays powered on and transfers the VIP without losing the logged-in user session or uploaded image.
- **Procedure:**
  ```bash
  # On jlpena1-web1:
  systemctl stop httpd
  sleep 6
  # From work01:
  curl -sS -I http://10.0.9.248/user/login | grep -E "HTTP/|X-HA-Web-Node"
  ```
- **Expected Result:** Within `4–6s`, `X-HA-Web-Node` switches from `jlpena1-web1` to **`jlpena1-web2`**. Refreshing the `work01` browser stays logged in as `jlpena1` and renders the uploaded image cleanly.
- **Recovery (Observing `nopreempt`):**
  ```bash
  # On jlpena1-web1:
  systemctl start httpd
  sleep 5
  # Confirm web2 RETAINS VIP (zero second interruption):
  curl -sS -I http://10.0.9.248/user/login | grep -E "HTTP/|X-HA-Web-Node"
  ```
- **Outage-Window Upload Reverse-Sync Test:** While `web2` is MASTER, upload a second image (`failover-upload.png`) via `http://10.0.9.248/`. Wait 6 seconds and confirm `web2` automatically synced it back to `web1`:
  ```bash
  find /var/www/drupal/sites/default/files -name '*failover*' -ls
  ```

### Drill 17.2 — Layer 3 Failure: Application-Level Fault (`httpd` UP, Drupal HTTP 500)
- **Purpose:** Prove `check_drupal.sh` catches application-layer breakage even when `httpd` and `php-fpm` processes are still running.
- **Procedure:**
  ```bash
  # First perform planned switchback to web1:
  ssh root@192.168.10.12 "systemctl restart keepalived" && sleep 4
  # On jlpena1-web1, inject HTTP 500 while httpd stays RUNNING:
  cp -a /var/www/drupal/index.php /var/www/drupal/index.php.drillbak
  printf '<?php http_response_code(500); echo "Simulated Fatal Error"; ?>\n' > /var/www/drupal/index.php
  sleep 6
  # Verify httpd is still active on web1, YET VIP moved to web2:
  systemctl is-active httpd
  curl -sS -I http://10.0.9.248/user/login | grep -E "HTTP/|X-HA-Web-Node"
  ```
- **Expected Result:** `web1` reports `httpd: active`, while `http://10.0.9.248/user/login` returns `HTTP/1.1 200 OK` served by `X-HA-Web-Node: jlpena1-web2`.
- **Recovery:**
  ```bash
  mv -f /var/www/drupal/index.php.drillbak /var/www/drupal/index.php
  chown apache:apache /var/www/drupal/index.php && restorecon -v /var/www/drupal/index.php
  ```

### Drill 17.3 — Layer 1 Failure: Complete Primary VM Crash (`poweroff`)
- **Purpose:** Prove VRRP failover survives catastrophic hypervisor/VM loss.
- **Procedure (on `overlord08`):**
  ```bash
  VBoxManage controlvm "jlpena1_drupal_web1" poweroff
  ```
- **Expected Result:** Within `~3.6s`, `jlpena1-web2` claims `10.0.9.248/24`; `work01` continues browsing and editing Drupal with zero session loss.
- **Recovery & Planned Switchback:**
  ```bash
  # On overlord08:
  VBoxManage startvm "jlpena1_drupal_web1" --type headless
  # After web1 boots and joins as BACKUP, perform planned graceful switchback:
  # (on web2): systemctl restart keepalived
  ```

---

## 18. Troubleshooting Guide

Follow layered top-down isolation—never randomly reinstall services:

| Symptom | Diagnostic Commands | Likely Root Cause & Resolution |
| :--- | :--- | :--- |
| Browser cannot connect to `http://10.0.9.248/` | `ip -4 addr show enp0s3` on both web nodes; `firewall-cmd --list-all` | VIP missing on both nodes (check `journalctl -u keepalived`) or `http` missing from `firewalld`. |
| Both `web1` and `web2` hold `10.0.9.248` (Split-VIP) | `firewall-cmd --list-protocols`; `tcpdump -i enp0s3 proto 112` | VRRP blocked by `firewalld` (`firewall-cmd --permanent --add-protocol=vrrp && firewall-cmd --reload`) or mismatched `virtual_router_id`/`auth_pass`. |
| Stopping `httpd` does NOT trigger failover | `/usr/local/bin/check_drupal.sh; echo $?`; `ausearch -m avc -ts recent` | SELinux denied script execution or `weight -20` insufficient (`101 - 20 = 81 < 100`). Confirm `keepalived_connect_any = on` and `script_user root`. |
| User logged out upon failover to `web2` | `grep hash_salt /var/www/drupal/sites/default/settings.local.php` on both nodes | Mismatched `$settings['hash_salt']` between `web1` and `web2`. Sync identical `hash_salt` and clear Drupal cache. |
| Uploaded image returns 404 after failover | `journalctl -t drupal-files-sync -n 20`; `systemctl status drupal-files-sync.timer` | SSH key not authorized between `web1` and `web2`, or peer unreachable on `enp0s8`. Re-run `00_bootstrap_identity.yml`. |
| Drupal returns HTTP 500 ("Unexpected error") | `tail -n 30 /var/log/httpd/drupal_error.log`; `curl -s "http://127.0.0.1:8404/stats;csv"` | Local HAProxy down or all Galera backends down. Verify `systemctl status haproxy` and see Manual 2 §16. |

---

## 19. Appendix A: Bonus A — Bash & Ansible Automation Reference

### A.1 Automation Scope & Architecture
To satisfy **Bonus A (+5%)**, every repetitive step in this manual is automated via parameterized, idempotent Bash scripts (on `overlord08`) and Ansible playbooks (on `jlpena1_drupal_web1`):

| Artifact Path | Execution Host | Responsibility |
| :--- | :--- | :--- |
| `automation/host/01_provision_vms.sh` | `overlord08` (`jlpena1`) | Clones `CMSC191.vdi` ×5, sets RAM/CPU/NICs, boots VMs, prints DHCP IPs |
| `automation/host/03_cluster_power.sh` | `overlord08` (`jlpena1`) | Ordered cluster power control (`status`, `start`, `stop`, `stop-legacy`) |
| `automation/ansible/playbooks/00_bootstrap_identity.yml` | `jlpena1-web1` (`root`) | Sets RFC hostnames, regenerates `machine-id`/SSH keys once, configures `enp0s8`, `/etc/hosts`, SSH mesh |
| `automation/ansible/playbooks/02_deploy_ha_web.yml` | `jlpena1-web1` (`root`) | Installs Apache, PHP 8.5, Drupal 11.4.14, HAProxy, Keepalived, `check_drupal.sh`, `rsync` timer, SELinux & firewalld |
| `automation/ansible/playbooks/04_verify_cluster.yml` | `jlpena1-web1` (`root`) | Read-only end-to-end verification (`changed=0`) across all 5 VMs |
| `automation/scripts/fail_drill_helper.sh` | `jlpena1-web1` (`root`) | Repeatable Layer 2, Layer 3, DB, and DR failure drill runner |

### A.2 Key Parameterized Variables (`automation/ansible/inventory/group_vars/all.yml`)
- Network & VIP: `ha_vip: "10.0.9.248"`, `vrrp_router_id: 59`, `vrrp_nopreempt: true`, `private_network_cidr: "192.168.10.0/24"`.
- Application: `drupal_version: "11.4.14"`, `drupal_web_root: "/var/www/drupal"`, `drupal_files_dir: "/var/www/drupal/sites/default/files"`.
- Secrets (supplied via `ansible-vault` or ignored `-e @/root/secrets.yml`, never hardcoded): `vault_vrrp_auth_pass`, `vault_drupal_db_password`, `vault_drupal_hash_salt`.

### A.3 Execution Commands & Idempotency Proof
```bash
# 1. Provision all 5 VMs on overlord08:
./automation/host/01_provision_vms.sh --stop-legacy

# 2. From jlpena1-web1 (after copying automation/ -> /root/cmsc191-automation, installing ansible-core, and populating /root/secrets.yml):
cd /root/cmsc191-automation/ansible
ansible-playbook -i inventory/bootstrap_hosts.ini playbooks/00_bootstrap_identity.yml
ansible-playbook -e @/root/secrets.yml playbooks/01_deploy_galera_db.yml
ansible-playbook -e @/root/secrets.yml playbooks/02_deploy_ha_web.yml
# (Complete Drupal Web Installer at http://10.0.9.248/core/install.php & lock settings.php to 0444)
ansible-playbook -e @/root/secrets.yml playbooks/03_configure_backups.yml
ansible-playbook -e @/root/secrets.yml playbooks/04_verify_cluster.yml

# 3. Re-run Playbook 02 to demonstrate idempotency (target: changed=0, failed=0):
ansible-playbook -e @/root/secrets.yml playbooks/02_deploy_ha_web.yml
```

### A.4 Assumptions, Prerequisites, and Limitations
- **Prerequisites:** `overlord08` has VirtualBox installed and `/home/jlpena1/Downloads/CMSC191.vdi` present; `drupal-11.4.14.tar.gz` is pre-staged on `web1`/`web2` if the lab network blocks direct outbound internet downloads.
- **Zero Galaxy Dependencies:** All playbooks use strictly `ansible.builtin` modules so they execute 100% offline with stock `ansible-core 2.20.7` from `10.0.9.18`.
- **Known Limitations:**
  1. Initial Drupal site wizard (`/core/install.php`) runs once interactively in the browser (or optionally via Drush) after `02_deploy_ha_web.yml` prepares the environment.
  2. File upload synchronization has a worst-case **RPO of 5 seconds** (timer cadence); a simultaneous hard poweroff of `web1` within 0–5 seconds of an upload could miss that single unsynced file. Production environments requiring RPO=0 use clustered POSIX/object storage (e.g., CephFS, GlusterFS, or S3-compatible MinIO).
  3. HTTP (port 80) is used inside the isolated ICS lab network; production internet-facing deployments should terminate TLS 1.3 (`443/tcp`) with signed X.509 certificates on Apache.
