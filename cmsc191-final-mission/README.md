# CMSC 191 Final Mission — The DevOps Executive
### Enterprise High-Availability Drupal 11.4.14 Infrastructure (Active-Passive HA-Web + 3-Node MariaDB 11.8 Galera HA-DB + Bash/Ansible Automation)

**Course:** CMSC 191 — Scalable Computing Infrastructure for Cloud, Artificial Intelligence, and High-Performance Systems  
**Institution:** Institute of Computer Science, University of the Philippines Los Baños (UPLB)  
**Instructor:** Prof. Jaderick P. Pabico  
**Author / VP for DevOps:** Justin Dayne Bryant L. Pena (`jlpena1`)  
**Target Environment:** Oracle VirtualBox (Headless CLI) on `overlord08` (`10.0.9.8`), Fedora Server 44 (`CMSC191.vdi`)

---

## 1. Executive Summary

This repository contains the complete, reproducible infrastructure design, installation manuals, vector architecture diagrams, Bash/Ansible automation suite, and time-boxed laboratory execution runbook for **CMSC 191 Final Mission: The DevOps Executive**.

The infrastructure deploys **Drupal 11.4.14** (Option 3 FOSS application) across a **five-node Fedora Server 44 VirtualBox cluster** engineered to eliminate single points of failure across both the web/application tier and the database tier:

- **HA-Web Tier (Active-Passive):** Two web nodes (`jlpena1_drupal_web1` and `jlpena1_drupal_web2`) running **Apache HTTP Server (`httpd`)**, **PHP 8.5 (`php-fpm`)**, **Keepalived 2.2.8** (`VRRP`, `virtual_router_id 59`, VIP `10.0.9.248/24`, non-preemptive `nopreempt` policy), three-layer health monitoring (`/usr/local/bin/check_drupal.sh`), database-backed sessions, and active-master-gated `rsync` synchronization of `sites/default/files`.
- **HA-DB Tier (Bonus B + Bonus C — Advanced HA-DB):** A **three-node MariaDB 11.8.8 Galera 26.4.27 synchronous multi-master cluster** (`jlpena1_drupal_db1`, `jlpena1_drupal_db2`, `jlpena1_drupal_db3`) on an isolated private VirtualBox internal network (`drupal-private-jlpena1`, `192.168.10.0/24`) with odd-node quorum (split-brain prevention), **local HAProxy 3.0.31** per web node (`127.0.0.1:3306`) using Galera-aware HTTP health probes (`wsrep_local_state = 4` + `Primary` on TCP `9200`) and active-backup write routing (`db1` primary, `db2`/`db3` failover backups) to prevent multi-writer deadlocks, plus independent off-node automated backups (`mariadb-dump --single-transaction` + gzip + SHA-256 + 7-day retention).
- **Automation Suite (Bonus A):** Parameterized, idempotent VirtualBox provisioning and rolling NIC-detachment Bash scripts for non-root `jlpena1@overlord08`, paired with a 5-stage **Ansible** playbook pipeline executed from `jlpena1_drupal_web1`.

---

## 2. Phase 0 Ground-Truth Verification Summary

Prior to scaffolding, all course documents (`Mission 01` through `Mission 04`, `Dynamic Vectoring 01.2`, `Final Mission 05.0`, and `CMSC 191 - Report.pdf`) were audited against the target architecture:

| Verification Item | Ground-Truth Lab Fact | Architectural Alignment |
| :--- | :--- | :--- |
| Hypervisor Host (`work02`) | `overlord08` (`10.0.9.8`), 12 threads, 15 GiB RAM, host NIC `enp3s0` | 5 VMs use **10 GiB RAM / 7 vCPUs** (5 GiB headroom for host OS); Mission 04 VMs powered off first |
| Base Image | `/home/jlpena1/Downloads/CMSC191.vdi` (Fedora Server 44, Kernel `7.2.5-200.fc44`, PHP `8.5.10`) | Cloned 5× via `VBoxManage clonemedium disk`; unique `/etc/machine-id` & SSH host keys regenerated |
| Guest NIC Naming | `enp0s3` (Bridged NIC 1), `enp0s8` (Internal Network NIC 2) | Confirmed from Mission 03/04 `ip -4 address` captures |
| Local DNF Mirror | `http://10.0.9.18/fedora/updates/$releasever/Everything/$basearch/` | Verified pre-configured on `CMSC191.vdi`; validated in `00_bootstrap_identity.yml` |
| Assigned Lab VIP | `10.0.9.248/24` (Mission 04 used `VRID 58` on `192.168.0.0/24`) | Final Mission uses `10.0.9.248/24` with **`VRID 59`** on isolated **`drupal-private-jlpena1` (`192.168.10.0/24`)** |
| Static Hostname RFC Compliance | Fedora `hostnamectl` strips underscores (`jlpena1_db` → `jlpena1db`) | Guest hostnames use RFC-1123 hyphens (`jlpena1-web1`, `jlpena1-db1`, etc.) while VirtualBox VM names keep `jlpena1_drupal_*` |
| SELinux Enforcement | Mandatory `Enforcing` mode (never `setenforce 0`) | Explicit SELinux booleans (`httpd_can_network_connect_db`, `httpd_can_network_connect`, `keepalived_connect_any`, `haproxy_connect_any`), `semanage port` for Galera (`4567/4568/4444`), and `restorecon` |
| Secret Hygiene | Mission 02/04/05 prohibit plaintext passwords/keys in reports/submissions | All scripts, Ansible `group_vars/all.yml`, and manuals use parameterized placeholders or Ansible Vault variables |

### 2.1 Continuity & Deviations from Prior Missions (Missions 03–04)

This project reuses the operational conventions established in the earlier missions and extends them for a new application and a bonus HA-DB tier.

**Preserved conventions**
- Same hypervisor workflow: VirtualBox CLI (`VBoxManage`), bridged NIC (`enp0s3`) for client access + private Internal Network NIC (`enp0s8`) for server traffic with `ipv4.never-default yes`.
- Same HA pattern: Keepalived VRRP active-passive with the VIP on the bridged segment (Mission 04's approach), and unique `/etc/machine-id` + SSH host keys regenerated after disk cloning (`systemd-machine-id-setup`, `ssh-keygen -A`).
- Same security posture: SELinux left **Enforcing** (never `setenforce 0`), `firewall-cmd` rules, least-privilege MariaDB accounts bound to specific hosts, and no secrets in any submitted artifact.
- Same command vocabulary for common operations (`VBoxManage`, `nmcli`, `firewall-cmd`, `dnf`, `systemctl`, `mariadb`, `keepalived`, `curl`, `ip`).

**Deliberate changes (documented, not drift)**

| Area | Missions 03/04 | Final Mission | Rationale |
| :--- | :--- | :--- | :--- |
| Private subnet | `192.168.0.0/24` | `192.168.10.0/24` | Fresh 5-node topology on its own DB segment, distinct from the earlier OpenCart network. |
| Internal network name | `opencart-private` | `drupal-private-jlpena1` | New application and VM set; name is namespaced to student + app. |
| Guest hostname | `<user>_web1` | `jlpena1-web1` | RFC-1123 hyphens; Fedora strips underscores from static hostnames. VirtualBox VM names keep the `jlpena1_drupal_*` convention. |
| HA entry point | separate `<user>_ha` VM | Keepalived co-located on web1/web2 | Removes a SPOF and a VM; permitted by the Final Mission's design freedom. |
| Session store | NFS shared directory | Drupal native DB-backed sessions | Removes the NFS SPOF; sessions live in the Galera cluster and survive any web-node failure. |
| Additions | — | HAProxy, 3-node Galera, `semanage`, automated `mariadb-dump` backups | Required for Bonus B/C (advanced HA-DB) and the backup/recovery deliverable. |

**Collision note:** the bridged VIP is `10.0.9.248/24` with `VRID 59` (Mission 04 used `VRID 58`), so the two deployments cannot collide on the shared bridged segment.

---

## 3. Five-Node Cluster Inventory & Addressing Plan

| VirtualBox VM Name | Guest Hostname | Role | RAM / vCPU | Bridged NIC (`enp0s3` → `enp3s0`) | Private NIC (`enp0s8` → `drupal-private-jlpena1`) |
| :--- | :--- | :--- | :---: | :--- | :--- |
| `jlpena1_drupal_web1` | `jlpena1-web1` | Primary Web (Initial MASTER), Keepalived, HAProxy, Ansible Control | 2048 MB / 2 | DHCP (`10.0.9.x`) + **VIP `10.0.9.248/24`** | `192.168.10.11/24` |
| `jlpena1_drupal_web2` | `jlpena1-web2` | Standby Web (BACKUP), Keepalived, HAProxy | 2048 MB / 2 | DHCP (`10.0.9.y`) | `192.168.10.12/24` |
| `jlpena1_drupal_db1` | `jlpena1-db1` | Galera Bootstrap Seed / HAProxy Primary Write Target | 2048 MB / 1 | Temporary during setup → `--nic1 none` | `192.168.10.21/24` |
| `jlpena1_drupal_db2` | `jlpena1-db2` | Galera Cluster Node 2 / HAProxy Failover Backup 1 | 2048 MB / 1 | Temporary during setup → `--nic1 none` | `192.168.10.22/24` |
| `jlpena1_drupal_db3` | `jlpena1-db3` | Galera Cluster Node 3 / Quorum / Failover Backup 2 / Backup Source | 2048 MB / 1 | Temporary during setup → `--nic1 none` | `192.168.10.23/24` |
| **Total Allocation** | **5 VMs** | **Full HA-Web + HA-DB Stack** | **10 GiB / 7 vCPU** | **VIP `10.0.9.248/24`** | **`192.168.10.0/24`** |

---

## 4. Repository Structure

```text
cmsc191-final-mission/
├── README.md                                  # Master overview, architecture summary, rubric traceability matrix
├── diagrams/
│   ├── 01_ha_web_architecture.svg             # Active-Passive HA-Web: work01 -> VIP -> web1/web2 + rsync + HAProxy
│   ├── 02_ha_db_galera_topology.svg           # 3-Node MariaDB Galera topology, HAProxy routing, & off-node backup flow
│   └── 03_full_stack_request_flow.svg         # End-to-end request path & multi-layer failover state machine
├── automation/                                # Bonus A (+5%): Parameterized, idempotent Bash & Ansible automation
│   ├── host/
│   │   ├── 01_provision_vms.sh                # Clones CMSC191.vdi x5 on overlord08, configures RAM/CPU/NICs & boots
│   │   ├── 02_detach_db_bridged.sh            # Rolling NIC1 detachment on db3 -> db2 -> db1 without quorum loss
│   │   └── 03_cluster_power.sh                # Ordered start/stop/status/ip helper for all 5 VMs
│   ├── ansible/
│   │   ├── ansible.cfg                        # Control node SSH/privilege/output defaults
│   │   ├── inventory/hosts.ini                # Parameterized inventory (web_nodes, db_nodes, galera_bootstrap)
│   │   ├── inventory/group_vars/all.yml       # Single source of truth for IPs, VIP, VRID, Drupal 11.4.14, secret placeholders
│   │   ├── playbooks/
│   │   │   ├── 00_bootstrap_identity.yml      # Hostnames, /etc/machine-id, SSH keys, static enp0s8 IPs, /etc/hosts, DNF check
│   │   │   ├── 01_deploy_galera_db.yml        # MariaDB 11.8 + Galera, firewalld, SELinux, bootstrap & join, healthcheck daemon
│   │   │   ├── 02_deploy_ha_web.yml           # Apache, PHP 8.5, Drupal 11.4.14, HAProxy 3.0, Keepalived 2.2.8, rsync timer
│   │   │   ├── 03_configure_backups.yml       # Automated db3 backup script, systemd timer, & off-node archive on web1
│   │   │   └── 04_verify_cluster.yml          # Automated end-to-end readiness & health audit playbook
│   │   └── templates/                         # Jinja2 templates for Galera, HAProxy, Keepalived, Apache, Drupal, systemd units
│   └── scripts/
│       ├── backup_drupal_db.sh                # Parameterized logical dump + gzip + SHA-256 + 7-day retention + off-node sync
│       ├── restore_drupal_db.sh               # Checksum-verified disaster recovery restore script
│       └── fail_drill_helper.sh               # Controlled web, app, DB, and DR failure drill runner
├── manuals/
│   ├── Manual_1_HA_Web_Drupal.md              # Complete reproducible HA-Web Installation Manual (all 18 required topics)
│   └── Manual_2_HA_DB_MariaDB_Galera.md       # Complete reproducible HA-DB Installation Manual (all 16 required topics)
└── lab_runbook/
    ├── LAB_EXECUTION_PLAYBOOK.md              # Time-boxed 2.5-hour lab execution guide for overlord08 & work01
    └── EVIDENCE_CAPTURE_CHECKLIST.md          # Complete screenshot & terminal output capture checklist for grading
```

---

## 5. Rubric Traceability Matrix (100% Core + 25% Bonus = 125% Target)

| Evaluation Criterion | Weight | Primary Deliverable(s) | Key Verification Evidence |
| :--- | :---: | :--- | :--- |
| **Design of HA-Web** | 15% | [Manual_1_HA_Web_Drupal.md](manuals/Manual_1_HA_Web_Drupal.md) (§1–§5, §10–§14), [01_ha_web_architecture.svg](diagrams/01_ha_web_architecture.svg), [03_full_stack_request_flow.svg](diagrams/03_full_stack_request_flow.svg) | Active-passive Keepalived VRRP (`VRID 59`), 3-layer health check, `nopreempt` rationale, DB sessions + active-master `rsync`, non-NFS DB decoupling |
| **Installation Manual of HA-Web** | 15% | [Manual_1_HA_Web_Drupal.md](manuals/Manual_1_HA_Web_Drupal.md) (all 18 topics + 7-part procedure structure + Automation Appendix) | Every procedure includes Purpose, Prerequisites, Procedure, Expected Result, Explanation, Verification, Troubleshooting |
| **Design of HA-DB** | 20% | [Manual_2_HA_DB_MariaDB_Galera.md](manuals/Manual_2_HA_DB_MariaDB_Galera.md) (§1–§4, §8–§12), [02_ha_db_galera_topology.svg](diagrams/02_ha_db_galera_topology.svg) | 3-node synchronous Galera quorum, local HAProxy Galera-aware active-backup routing, private network isolation, independent off-node backup & DR |
| **Installation Manual of HA-DB** | 20% | [Manual_2_HA_DB_MariaDB_Galera.md](manuals/Manual_2_HA_DB_MariaDB_Galera.md) (all 16 topics + 7-part procedure structure + Automation Appendix) | Reproducible from clean Fedora Server 44 VMs, SELinux Enforcing, exact Galera/HAProxy/backup configs |
| **Implementation up to HA-Web** | 10% | VirtualBox VMs `web1`/`web2` + [EVIDENCE_CAPTURE_CHECKLIST.md](lab_runbook/EVIDENCE_CAPTURE_CHECKLIST.md) (Slots W1–W12) | Live Drupal 11.4.14 at `http://10.0.9.248/`, VIP failover on `httpd` stop, app fault, and VM poweroff, session + upload continuity |
| **Implementation up to HA-DB** | 20% | VirtualBox VMs `db1`/`db2`/`db3` + [EVIDENCE_CAPTURE_CHECKLIST.md](lab_runbook/EVIDENCE_CAPTURE_CHECKLIST.md) (Slots D1–D12) | Live 3-node Galera `wsrep_cluster_size=3`, detached bridged NICs, automated backup + `DROP TABLE` disaster recovery drill |
| **Bonus A — Automation (Bash/Ansible)** | +5% | `automation/host/*`, `automation/ansible/*`, `automation/scripts/*`, plus Automation Appendices in both manuals | Full VM provisioning, idempotent Ansible playbooks (`changed=0` on re-run), automated verification & backup timers |
| **Bonus B — Advanced HA-DB Manual** | +10% | [Manual_2_HA_DB_MariaDB_Galera.md](manuals/Manual_2_HA_DB_MariaDB_Galera.md) (§2, §8–§10, §15–§16) | Full Galera certification model, flow control, IST/SST recovery, split-brain quorum math, HAProxy HTTP probe (`9200`), limitations |
| **Bonus C — Advanced HA-DB Implementation** | +10% | Live 3-node Galera + HAProxy failover + [EVIDENCE_CAPTURE_CHECKLIST.md](lab_runbook/EVIDENCE_CAPTURE_CHECKLIST.md) (Slots B1–B6) | Controlled `db1` kill → HAProxy auto-promotes `db2` → Drupal stays online & writable → `db1` rejoins via IST with zero data loss |

---

## 6. Quick-Start Deployment Overview

For full step-by-step instructions, see [lab_runbook/LAB_EXECUTION_PLAYBOOK.md](lab_runbook/LAB_EXECUTION_PLAYBOOK.md):

1. **On `overlord08` (`work02`):** Power off legacy Mission 04 VMs, then run `./automation/host/01_provision_vms.sh` to clone `CMSC191.vdi` into all 5 VMs and retrieve their initial bridged IPs.
2. **On `jlpena1_drupal_web1` (Ansible Control Node):** Install `ansible-core`, copy `automation/` to `/root/cmsc191-automation/`, populate secret variables (`/root/secrets.yml`), and execute playbooks `00` through `04` from `/root/cmsc191-automation/ansible/`.
3. **On `overlord08` (`work02`):** Run `./automation/host/02_detach_db_bridged.sh` to detach temporary bridged NICs (`--nic1 none`) from `db3` → `db2` → `db1` one node at a time with zero Galera quorum loss.
4. **Verification & Drills:** Execute `ansible-playbook playbooks/04_verify_cluster.yml` and run the controlled failure drills in `automation/scripts/fail_drill_helper.sh` while capturing all artifacts listed in [lab_runbook/EVIDENCE_CAPTURE_CHECKLIST.md](lab_runbook/EVIDENCE_CAPTURE_CHECKLIST.md).
