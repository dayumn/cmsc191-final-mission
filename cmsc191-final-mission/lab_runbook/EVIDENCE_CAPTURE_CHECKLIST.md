# Empirical Lab Evidence Capture Checklist — CMSC 191 Final Mission
## Complete Verification Matrix for Grading (No Live Defense — Evidence Carries 100% Weight)

Because there is **no live defense**, every architectural claim in Manual 1 and Manual 2 must be backed by clean, timestamped, readable terminal outputs and browser screenshots captured from the live VirtualBox cluster on `overlord08`.

> **CRITICAL SECRET HYGIENE RULE:** Before exporting final manuals or reports to PDF, verify that **NO passwords, private SSH keys, `secrets.yml` contents, session cookie values, or `hash_salt` values** appear in any terminal capture or screenshot.

---

## Section 1 — HA-Web Implementation Evidence (Slots `W1`–`W12`, 10% Core + 15% Manual)

| Slot ID | Evidence Title | Exact Command / Action to Capture | Must Clearly Show | Status |
| :---: | :--- | :--- | :--- | :---: |
| **W1** | VirtualBox 5-VM Inventory | `VBoxManage list vms && VBoxManage list runningvms` on `overlord08` | All 5 `jlpena1_drupal_*` VMs registered & running | `[ ]` |
| **W2** | Distinct Web Identities & Dual NICs | `hostnamectl --static; cat /etc/machine-id; ip -br addr; ip route` on `web1` & `web2` | Distinct hostnames, distinct `machine-id`, `enp0s3` + `enp0s8` (`192.168.10.11/.12`), default route on `enp0s3` | `[ ]` |
| **W3** | Apache + PHP 8.5 Stack Active | `httpd -v; php -v; php -m \| grep -iE 'gd\|intl\|mbstring\|pdo_mysql\|xml\|zip\|opcache'; systemctl is-active httpd php-fpm` | PHP 8.5.10, all required modules, both services `active` | `[ ]` |
| **W4** | Firewalld & SELinux Enforcing (Web) | `getenforce; firewall-cmd --list-all; getsebool httpd_can_network_connect_db haproxy_connect_any keepalived_connect_any` | `Enforcing`, `http` + `vrrp` permitted, booleans `on` | `[ ]` |
| **W5** | Drupal 11.4.14 Status Report | Firefox on `work01` → `http://10.0.9.248/admin/reports/status` | Drupal 11.4.14, PHP 8.5, MariaDB 11.8.8, Trusted Host OK, `READ COMMITTED`, 0 errors | `[ ]` |
| **W6** | VIP Normal Ownership (`web1` MASTER) | `ip -4 addr show enp0s3` on `web1` & `web2` + `curl -I http://10.0.9.248/user/login` | `10.0.9.248/24` ONLY on `web1`; `X-HA-Web-Node: jlpena1-web1` | `[ ]` |
| **W7** | Session in DB + Active-Master File Sync | Upload `test-banner.png` in article; query `drupal.sessions`; `ls -Z` synced image on `web2` | Session row in MariaDB; `test-banner.png` present on `web2` within 5s with `httpd_sys_rw_content_t` | `[ ]` |
| **W8** | **Drill 1 (Layer 2):** `httpd` Stop Failover | `systemctl stop httpd` on `web1`; refresh logged-in Firefox tab w/ DevTools Network header | VIP moves to `web2`; `X-HA-Web-Node: jlpena1-web2`; user stays logged in & image loads | `[ ]` |
| **W9** | **Recovery (`nopreempt`):** `web1` Restored | `systemctl start httpd` on `web1`; `ip -4 addr show enp0s3` on both nodes | `web2` **retains** VIP `10.0.9.248` (no second interruption/flapping) | `[ ]` |
| **W10** | Outage Upload Reverse-Sync & Planned Switchback | Upload `failover-upload.png` while `web2` is MASTER → verify on `web1` → `fail_drill_helper.sh web-switchback` | File synced `web2 → web1`; VIP cleanly returns to `web1` on operator command | `[ ]` |
| **W11** | **Drill 2 (Layer 3):** App HTTP 500 Failover | `fail_drill_helper.sh web-app-fail` + `systemctl is-active httpd` on `web1` + `curl -I http://10.0.9.248/user/login` | `httpd` still `active` on `web1`, yet `check_drupal.sh` triggered failover to `web2` (`HTTP 200`) | `[ ]` |
| **W12** | **Drill 3 (Layer 1):** Hard `web1` VM `poweroff` | `VBoxManage controlvm jlpena1_drupal_web1 poweroff` on `overlord08` + live Firefox refresh | VIP moves to `web2` in `~3.6s`; logged-in Drupal session survives intact | `[ ]` |

---

## Section 2 — HA-DB Implementation & Backup/DR Evidence (Slots `D1`–`D12`, 20% Core + 20% Manual)

| Slot ID | Evidence Title | Exact Command / Action to Capture | Must Clearly Show | Status |
| :---: | :--- | :--- | :--- | :---: |
| **D1** | DB VM Specs & Resource Budget | `VBoxManage showvminfo jlpena1_drupal_db1 \| grep -E "Name:\|Memory\|CPUs\|NIC"` + `free -h` on `overlord08` | `2048MB / 1 CPU` per DB VM; host RAM safely under 15 GiB | `[ ]` |
| **D2** | Distinct DB Identities & Private IPs | `hostnamectl --static; cat /etc/machine-id; ip -br addr` on `db1`, `db2`, `db3` | `jlpena1-db1/2/3`, unique machine IDs, `192.168.10.21/22/23` | `[ ]` |
| **D3** | MariaDB 11.8.8 + Galera 26.4.27 Config | `mariadb --version; rpm -q mariadb-server-galera galera; cat /etc/my.cnf.d/60-galera.cnf` | Exact versions, `bind-address=192.168.10.2x`, `READ-COMMITTED`, `gcomm://` | `[ ]` |
| **D4** | 3-Node Galera Quorum Healthy | `SHOW STATUS WHERE Variable_name IN ('wsrep_cluster_size','wsrep_cluster_status','wsrep_local_state_comment','wsrep_ready','wsrep_incoming_addresses');` on all 3 DBs | `size=3`, `Primary`, `Synced`, `ready=ON`, all 3 IPs listed | `[ ]` |
| **D5** | Least-Privilege DB Accounts (No `'%'`) | `SELECT User, Host FROM mysql.user WHERE User IN ('drupal','haproxy_check','drupal_backup');` + `SHOW GRANTS FOR 'drupal'@'192.168.10.11';` | Strictly `192.168.10.11`, `192.168.10.12`, and `localhost` | `[ ]` |
| **D6** | DB Firewalld Rich Rules & SELinux Ports | `getenforce; firewall-cmd --list-rich-rules; semanage port -l \| grep mysqld_port_t` on `db1` | `Enforcing`, strict rich rules for `3306/9200/4567/4568/4444`, ports labeled `mysqld_port_t` | `[ ]` |
| **D7** | Bridged NIC1 Detached (`--nic1 none`) | `for vm in jlpena1_drupal_db{1,2,3}; do echo "=== $vm ==="; VBoxManage showvminfo "$vm" \| grep -E "NIC [12]:"; done` + `ip -br addr` on `db1` | `NIC 1: disabled`, `NIC 2: drupal-private-jlpena1`, zero `10.0.9.x` IP on DBs | `[ ]` |
| **D8** | Local HAProxy 3.0.31 Active & Stats | `curl -s "http://127.0.0.1:8404/stats;csv" \| grep galera_cluster` + `ss -tlnp \| grep -E '3306\|8404'` | Bound strictly to `127.0.0.1`; `db1` PRIMARY UP, `db2`/`db3` BACKUP UP | `[ ]` |
| **D9** | Automated Backup Timer & Off-Node Archive | `systemctl list-timers drupal-db-backup.timer` on `db3` + `ls -lh /var/backups/drupal-db/ && sha256sum -c ...` on `web1` | Timer active, `.sql.gz` + `.sha256` present on `web1`, `sha256sum -c` returns `OK` | `[ ]` |
| **D10** | **DR Drill Step 1:** Replicated `DROP TABLE` | `DROP TABLE node_field_data;` on `db1` + `SHOW TABLES LIKE 'node_field_data'` on `db1`, `db2`, `db3` | Proves logical error replicated synchronously to all 3 nodes (`0` rows) | `[ ]` |
| **D11** | **DR Drill Step 2:** Verified Restore Execution | `/usr/local/bin/restore_drupal_db.sh "$(ls -1t /var/backups/drupal-db/drupal_*.sql.gz \| head -n 1)"` on `db3` | Shows `sha256sum OK`, `gzip -t OK`, Primary quorum check, clean import | `[ ]` |
| **D12** | **DR Drill Step 3:** Restored Data Across All 3 Nodes | `SELECT COUNT(*) FROM node_field_data` on `db1`, `db2`, `db3` + reloaded Drupal front page | Identical restored row counts on all 3 DB nodes + live portal intact | `[ ]` |

---

## Section 3 — Bonus A Automation Evidence (Slots `A1`–`A5`, +5% Bonus)

| Slot ID | Evidence Title | Exact Command / Action to Capture | Must Clearly Show | Status |
| :---: | :--- | :--- | :--- | :---: |
| **A1** | Automated Host Provisioning | Output of `./automation/host/01_provision_vms.sh --stop-legacy` | Clones & provisions all 5 VMs with final summary table | `[ ]` |
| **A2** | Ansible Connectivity Over Private Net | `ansible --version && ansible all -m ping` on `jlpena1-web1` | `ansible-core 2.20.7` + `pong` from all 5 nodes (`192.168.10.x`) | `[ ]` |
| **A3** | Ansible Deployment Play Recaps | Play recaps of `00`, `01`, `02`, `03` playbooks | `failed=0`, `unreachable=0` across all 5 hosts | `[ ]` |
| **A4** | **Idempotency Proof** (Second Run) | Re-run `ansible-playbook -e @/root/secrets.yml playbooks/02_deploy_ha_web.yml` | `changed=0`, `failed=0` proving true declarative idempotency | `[ ]` |
| **A5** | Automated Verification Playbook | Full output of `ansible-playbook -e @/root/secrets.yml playbooks/04_verify_cluster.yml` | All assertions passed (`SELinux Enforcing`, `size=3`, single VIP, `HTTP 200`, valid SHA-256) | `[ ]` |

---

## Section 4 — Bonus C Advanced HA-DB Live Failover Evidence (Slots `B1`–`B6`, +10% Bonus)

| Slot ID | Evidence Title | Exact Command / Action to Capture | Must Clearly Show | Status |
| :---: | :--- | :--- | :--- | :---: |
| **B1** | Baseline Synchronous Replication | Create "Galera Sync Baseline" article → query `node_field_data` on `db1`, `db2`, `db3` | Identical article row present simultaneously on all 3 DB nodes | `[ ]` |
| **B2** | Controlled Primary DB Failure (`db1` Killed) | `fail_drill_helper.sh db-primary-fail` (or `VBoxManage controlvm jlpena1_drupal_db1 poweroff`) | `db1` `:9200` DOWN/503; `db2` & `db3` `:9200` return `200 OK (size=2 Primary)` | `[ ]` |
| **B3** | Automatic HAProxy Failover to `db2` | `curl -s "http://127.0.0.1:8404/stats;csv" \| grep galera_cluster` + `mariadb -h 127.0.0.1 -u drupal -p -e "SELECT @@hostname;"` | `db1` marked `DOWN`; SQL query automatically lands on **`jlpena1-db2`** | `[ ]` |
| **B4** | Live Drupal Write During `db1` Outage | Publish article **"Written During DB1 Outage"** in Firefox at `http://10.0.9.248/` + verify on `db2` & `db3` | Drupal remains 100% online & writable while `db1` is dead | `[ ]` |
| **B5** | Automatic `db1` Rejoin via IST (`size=3`) | `fail_drill_helper.sh db-primary-recover` + `journalctl -u mariadb -n 30` on `db1` | Logs IST catch-up; `:9200` returns `200 OK (size=3 state=4 Synced)` | `[ ]` |
| **B6** | Zero Data Loss Consistency Proof | Direct query on recovered `db1`: `SELECT nid, title FROM drupal.node_field_data;` | **"Written During DB1 Outage"** present on `db1` with zero manual intervention | `[ ]` |
