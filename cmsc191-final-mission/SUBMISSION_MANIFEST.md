# Submission Manifest — CMSC 191 Final Mission

> Portal rule: submit each deliverable **separately** (strictly **no zip**).
> Deadline: two days before the last day of grade submission (no fixed due date).
> This manifest maps every file to the §7 deliverable and rubric criterion it proves.

Legend: ✅ ready · 🟡 exists, needs export/update · ⏳ pending (needs lab evidence) · ❌ do not submit

---

## A. HA-web Design & Installation Manual (rubric: Design 15% + Manual 15%)

| File | Format | Status |
| :--- | :--- | :--- |
| `manuals/Manual_1_HA_Web_Drupal.md` → export to PDF | PDF | 🟡 export with diagrams + screenshots |
| `diagrams/01_ha_web_architecture.svg` | SVG/PDF | ✅ |
| `diagrams/03_full_stack_request_flow.svg` | SVG/PDF | ✅ |

## B. HA-DB Design & Installation Manual (rubric: Design 20% + Manual 20% + Bonus B 10%)

| File | Format | Status |
| :--- | :--- | :--- |
| `manuals/Manual_2_HA_DB_MariaDB_Galera.md` → export to PDF | PDF | 🟡 export with diagrams + screenshots |
| `diagrams/02_ha_db_galera_topology.svg` | SVG/PDF | ✅ |

## C. Automation Materials (rubric: Implementation + Bonus A 5%)

Attach each file individually:

| File | Status |
| :--- | :--- |
| `automation/host/01_provision_vms.sh` | ✅ |
| `automation/host/02_detach_db_bridged.sh` | ✅ |
| `automation/host/03_cluster_power.sh` | ✅ |
| `automation/ansible/ansible.cfg` | ✅ |
| `automation/ansible/inventory/hosts.ini` | ✅ |
| `automation/ansible/inventory/group_vars/all.yml` | ✅ |
| `automation/ansible/playbooks/00_bootstrap_identity.yml` | ✅ |
| `automation/ansible/playbooks/01_deploy_galera_db.yml` | ✅ |
| `automation/ansible/playbooks/02_deploy_ha_web.yml` | ✅ |
| `automation/ansible/playbooks/03_configure_backups.yml` | ✅ |
| `automation/ansible/playbooks/04_verify_cluster.yml` | ✅ |
| `automation/ansible/templates/*.j2` (13 templates) | ✅ |
| `automation/scripts/backup_drupal_db.sh` | ✅ |
| `automation/scripts/restore_drupal_db.sh` | ✅ |
| `automation/scripts/fail_drill_helper.sh` | ✅ |

## D. VirtualBox Implementation (rubric: Impl HA-web 10% + Impl HA-DB 20% + Bonus C 10%)

The VMs cannot pass through a portal. Submit a **Configuration Record + Evidence PDF** containing the captures below (see `lab_runbook/EVIDENCE_CAPTURE_CHECKLIST.md` for exact commands):

| Evidence set | Slots | Status |
| :--- | :--- | :--- |
| HA-Web implementation | W1–W12 | ⏳ capture in lab |
| HA-DB implementation + backup/DR | D1–D12 | ⏳ capture in lab |
| Automation proof | A1–A5 | ⏳ capture in lab |
| Advanced HA-DB failover (Bonus C) | B1–B6 | ⏳ capture in lab |

Configuration record to include on the first page: VM names, guest hostnames, bridged + private IPs, VIP `10.0.9.248/24`, VRID `59`, internal network `drupal-private-jlpena1`, and software versions (Drupal 11.4.14, MariaDB 11.8.8, Galera 26.4.27, HAProxy 3.0.31, Keepalived 2.2.8, PHP 8.5).

## E. Demonstration / Defense
No live defense (confirmed). Covered by the D evidence PDF + the two manuals.

---

## Also attach
- `README.md` (project index)
- `lab_runbook/EXECUTION_LOG.md` (optional; shows the work was actually executed)

## ❌ Do NOT submit
- Any `.zip`/archive.
- `secrets.yml`, private keys (`id_ed25519*`), passwords, session cookies.
- `CMSC 191 - Report.pdf` (personal notes; contains a root password) — removed from git tracking.

## Pre-submission checklist
- [ ] Manuals exported to PDF with diagrams and screenshots embedded.
- [ ] Every screenshot/terminal capture scrubbed of secrets (`secrets.yml`, passwords, cookies, hash_salt).
- [ ] All W/D/A/B evidence slots captured and marked ✅ in the evidence checklist.
- [ ] Each deliverable uploaded as its own file (no zip).
- [ ] Submitted at least two days before the grade-submission deadline.
