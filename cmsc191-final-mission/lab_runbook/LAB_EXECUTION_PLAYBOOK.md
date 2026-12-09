# Lab Execution Playbook — CMSC 191 Final Mission (`overlord08`)
## Time-Boxed Step-by-Step Deployment & Verification Guide (Target: 2.0 – 2.5 Hours)

**Workstations Used:**
- **`work01`** — ICS Lab Ubuntu GNOME desktop (browser + SSH terminals)
- **`overlord08` (`work02`, `10.0.9.8`)** — Non-root user `jlpena1` (VirtualBox CLI host, 15 GiB RAM / 12 threads)
- **`jlpena1_drupal_web1`** — Fedora Server 44 `root` (Ansible Control Node + Primary Web Node)

---

## Pre-Lab Preparation Checklist (Do Before Entering the ICS Lab!)

1. Download **`drupal-11.4.14.tar.gz`** onto a USB drive or your laptop/cloud storage (in case `overlord08` or VMs cannot reach `ftp.drupal.org` directly from the ICS LAN):
   ```bash
   curl -fLO https://ftp.drupal.org/files/projects/drupal-11.4.14.tar.gz
   ```
2. Bring this entire **`cmsc191-final-mission/`** folder (or push to a private GitHub repo / USB) so you can copy it directly onto `work01` → `overlord08` and `jlpena1_drupal_web1`.
3. Prepare one small test PNG image (`test-banner.png`) and a second image (`failover-upload.png`) on `work01` for live Drupal upload + `rsync` failover verification.

---

## Phase 1: Host Cleanup & 5-VM Provisioning on `overlord08` (T+00:00 → T+00:25)

### Step 1.0 — Obtain the project folder on `work01`
Nothing is assumed to already exist. Get the folder one of these ways:
- **From the submitted materials (authoritative):** the Automation Materials are submitted as separate files (deliverable C); place them back under the exact tree below.
- **Or from the public repo (if reachable):** `git clone https://github.com/dayumn/cmsc191-final-mission.git` (the project is the nested `cmsc191-final-mission/`).

Required layout (the playbooks' relative paths depend on it):
```text
cmsc191-final-mission/
└── automation/
    ├── host/        # 01_provision_vms.sh, 02_detach_db_bridged.sh, 03_cluster_power.sh
    ├── scripts/     # backup_drupal_db.sh, restore_drupal_db.sh, fail_drill_helper.sh
    └── ansible/     # ansible.cfg, playbooks/, templates/, inventory/ (hosts.ini + group_vars/)
```
Verify: `ls ~/cmsc191-final-mission/automation/host`

### Step 1.1 — Copy project folder to `overlord08` (from `work01`)
Run from the directory that contains the project folder:
```bash
scp -r cmsc191-final-mission jlpena1@10.0.9.8:~/
ssh jlpena1@10.0.9.8
```

### Step 1.2 — Verify Hardware Ceiling & Power Off Legacy Mission 04 VMs (on `overlord08`)
```bash
free -h
df -h "$HOME"
ls -lh "$HOME/Downloads/CMSC191.vdi"
VBoxManage list runningvms
```
If `jlpena1_web`, `jlpena1_web2`, or `jlpena1_db` are running, stop them cleanly and provision all 5 Final Mission VMs in one command:
```bash
cd ~/cmsc191-final-mission/automation/host
chmod +x *.sh
./01_provision_vms.sh --stop-legacy
```
> **Edge case (VDI UUID conflict):** if `clonemedium` fails with `Cannot register the hard disk ... because a hard disk ... already exists`, the golden base image shares a disk UUID with a still-registered legacy disk (e.g. `jlpena1_db.vdi`). `--stop-legacy` powers the VM off but does not unregister it. Re-run with `--rekey-base` (only when `CMSC191.vdi` is not attached to any VM):
> ```bash
> ./01_provision_vms.sh --stop-legacy --rekey-base
> ```
> **Capture Evidence:** Save `VBoxManage list vms`, `VBoxManage list runningvms`, and the 5-node provisioning summary table (Evidence Slots **A1**, **W1**, **D1**).

Record the 5 temporary Bridged DHCP IPs printed by `01_provision_vms.sh`:
- `WEB1_BRIDGED` = `10.0.9.___`
- `WEB2_BRIDGED` = `10.0.9.___`
- `DB1_BRIDGED`  = `10.0.9.___`
- `DB2_BRIDGED`  = `10.0.9.___`
- `DB3_BRIDGED`  = `10.0.9.___`

---

## Phase 2: Ansible Control Plane & Identity Bootstrap (T+00:25 → T+00:45)

### Step 2.1 — Stage Automation Suite & Drupal Tarball onto `jlpena1_drupal_web1` (from `work01`)
```bash
scp -r cmsc191-final-mission/automation root@<WEB1_BRIDGED>:/root/cmsc191-automation
scp drupal-11.4.14.tar.gz root@<WEB1_BRIDGED>:/root/drupal-11.4.14.tar.gz
scp drupal-11.4.14.tar.gz root@<WEB2_BRIDGED>:/root/drupal-11.4.14.tar.gz
ssh root@<WEB1_BRIDGED>
```

### Step 2.2 — Install `ansible-core` & Authorize Control Node SSH Key (on `web1`)
```bash
dnf -y install ansible-core sshpass
ssh-keygen -t ed25519 -N "" -f /root/.ssh/id_ed25519

# Push web1's public key to the other 4 VMs over their temporary bridged IPs
# (enter the base CMSC191.vdi root password once when prompted)
for IP in <WEB2_BRIDGED> <DB1_BRIDGED> <DB2_BRIDGED> <DB3_BRIDGED>; do
  ssh-copy-id -o StrictHostKeyChecking=no root@"$IP"
done
```

### Step 2.3 — Create Local Secrets File & Initial Bootstrap Inventory (on `web1`)
```bash
cd /root/cmsc191-automation/ansible

# Generate local secrets file (NEVER commit or screenshot this file!)
cat <<EOF > /root/secrets.yml
vault_vrrp_auth_pass: "$(openssl rand -hex 4)"
vault_drupal_db_password: "$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9')"
vault_drupal_backup_password: "$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9')"
vault_drupal_hash_salt: "$(openssl rand -hex 32)"
EOF
chmod 0600 /root/secrets.yml

# Create temporary bootstrap inventory using the initial bridged DHCP IPs
cat <<'EOF' > inventory/bootstrap_hosts.ini
[web_nodes]
jlpena1-web1 ansible_host=127.0.0.1 ansible_connection=local private_ip=192.168.10.11 keepalived_priority=101 peer_private_ip=192.168.10.12
jlpena1-web2 ansible_host=<WEB2_BRIDGED> private_ip=192.168.10.12 keepalived_priority=100 peer_private_ip=192.168.10.11

[db_nodes]
jlpena1-db1 ansible_host=<DB1_BRIDGED> private_ip=192.168.10.21 galera_node_name=galera_db1
jlpena1-db2 ansible_host=<DB2_BRIDGED> private_ip=192.168.10.22 galera_node_name=galera_db2
jlpena1-db3 ansible_host=<DB3_BRIDGED> private_ip=192.168.10.23 galera_node_name=galera_db3

[galera_bootstrap]
jlpena1-db1

[galera_joiners]
jlpena1-db2
jlpena1-db3

[backup_runner]
jlpena1-db3

[backup_archive]
jlpena1-web1

[drupal_cluster:children]
web_nodes
db_nodes
EOF
# Replace <WEB2_BRIDGED> .. <DB3_BRIDGED> with actual DHCP IPs!
nano inventory/bootstrap_hosts.ini
```

### Step 2.4 — Run Playbook 00 (Identities, `enp0s8` Private IPs, `/etc/hosts`, SSH Mesh)
```bash
ansible-playbook -i inventory/bootstrap_hosts.ini playbooks/00_bootstrap_identity.yml
# Immediately verify Ansible works over the permanent private inventory (192.168.10.x):
ansible all -m ping
```
> **Expected:** All 5 nodes return `SUCCESS => {"ping": "pong"}` over `192.168.10.11–23`!
> **Capture Evidence:** `ansible all -m ping` + unique hostnames & `/etc/machine-id` across all 5 VMs (Slots **W2**, **D2**, **A2**).

---

## Phase 3: Deploy 3-Node Galera HA-DB, HA-Web Stack & Backups (T+00:45 → T+01:20)

Execute the remaining playbooks sequentially from `/root/cmsc191-automation/ansible` on `jlpena1-web1`:

```bash
# 1. Deploy 3-node MariaDB 11.8.8 + Galera 26.4.27 + firewalld + SELinux + :9200 health probes
ansible-playbook -e @/root/secrets.yml playbooks/01_deploy_galera_db.yml

# 2. Deploy Apache, PHP 8.5, Drupal 11.4.14, Local HAProxy 3.0.31, Keepalived 2.2.8, & 5s rsync timer
ansible-playbook -e @/root/secrets.yml playbooks/02_deploy_ha_web.yml
```

### Complete Drupal 11.4.14 Web Installer (Once!)
1. On `work01`, open Firefox → **`http://10.0.9.248/core/install.php`**.
2. Select **English** → **Standard** profile → confirm **0 errors** on Requirements check.
3. Wait ~60 seconds while Drupal populates all tables into Galera (replicated across `db1`, `db2`, `db3`).
4. Set Site Name (`CMSC 191 Enterprise Portal`), Email (`jlpena1@up.edu.ph`), Admin user (`jlpena1`), and save.
5. Lock `settings.php` on both web nodes:
   ```bash
   ansible web_nodes -m shell -a "chmod 444 /var/www/drupal/sites/default/settings.php && chmod 555 /var/www/drupal/sites/default"
   ```
6. Configure the automated daily backup timer on `db3` + off-node archive on `web1` and capture the initial populated baseline dump:
   ```bash
   ansible-playbook -e @/root/secrets.yml playbooks/03_configure_backups.yml
   ```
7. **Demonstrate Ansible Idempotency (Bonus A Proof):**
   ```bash
   ansible-playbook -e @/root/secrets.yml playbooks/02_deploy_ha_web.yml
   ansible-playbook -e @/root/secrets.yml playbooks/04_verify_cluster.yml
   ```
   > **Capture Evidence:** Playbook recap showing `failed=0` (and `changed=0` on re-run), Drupal Status Report (`/admin/reports/status`), and `04_verify_cluster.yml` output (Slots **A3**, **W3–W5**, **D3–D6**).

---

## Phase 4: Quorum-Safe Rolling Detachment of DB Bridged NICs (T+01:20 → T+01:35)

On **`overlord08`** (`work02`):
```bash
cd ~/cmsc191-final-mission/automation/host
./02_detach_db_bridged.sh
```
At each confirmation prompt (`db3` → `db2` → `db1`), confirm on `web1` that `wsrep_cluster_size = 3` and `http://10.0.9.248/` remained 100% online throughout!

> **Capture Evidence:** `for vm in jlpena1_drupal_db{1,2,3}; do echo "=== $vm ==="; VBoxManage showvminfo "$vm" | grep -E "NIC [12]:"; done` showing `NIC 1: disabled` + `ip -br addr` on `db1` showing only `enp0s8` (Slot **D7**).

---

## Phase 5: Controlled Failure Simulations & Evidence Capture (T+01:35 → T+02:20)

Playbook 02 already installed `/usr/local/bin/fail_drill_helper.sh` on `jlpena1-web1`.
Open Firefox on `work01` with **DevTools → Network tab** visible, logged in as `jlpena1` at `http://10.0.9.248/`.

1. **Create Baseline Article + Image Upload:** Create Article **"HA Continuity Verification Article"** with `test-banner.png`. Confirm `X-HA-Web-Node: jlpena1-web1` and image synced to `web2` (Slots **W6**, **W7**).
2. **Web Drill 1 — Layer 2 (`httpd` Stop):**
   ```bash
   /usr/local/bin/fail_drill_helper.sh web-httpd-fail
   ```
   Refresh browser on `work01`: confirm still logged in, image loads, `X-HA-Web-Node: jlpena1-web2` (Slot **W8**).
3. **Web Recovery (`nopreempt`) + Reverse-Sync Test:**
   ```bash
   /usr/local/bin/fail_drill_helper.sh web-httpd-recover
   ```
   Confirm `web2` retains VIP (`nopreempt`). Upload `failover-upload.png` on `http://10.0.9.248/`, wait 6s, prove it synced back to `web1`! Then run planned switchback:
   ```bash
   /usr/local/bin/fail_drill_helper.sh web-switchback
   ```
   (Slots **W9**, **W10**).
4. **Web Drill 2 — Layer 3 (Drupal HTTP 500 while `httpd` UP):**
   ```bash
   /usr/local/bin/fail_drill_helper.sh web-app-fail
   # Capture proof that httpd is active on web1 while VIP moved to web2!
   /usr/local/bin/fail_drill_helper.sh web-app-recover
   /usr/local/bin/fail_drill_helper.sh web-switchback
   ```
   (Slot **W11**).
5. **Web Drill 3 — Layer 1 (Hard `web1` VM `poweroff` on `overlord08`):**
   ```bash
   VBoxManage controlvm jlpena1_drupal_web1 poweroff
   # Verify browser stays logged in via web2 within 4s, then boot web1 back up:
   VBoxManage startvm jlpena1_drupal_web1 --type headless
   ```
   (Slot **W12**).
6. **DB Drill 1 (Bonus C) — Controlled `db1` Failure → Auto-Failover to `db2` + Write During Outage + IST Rejoin:**
   ```bash
   /usr/local/bin/fail_drill_helper.sh db-primary-fail
   ```
   - Confirm `db1` `:9200` returns `503`/DOWN, `db2` & `db3` report `size=2 Primary`, HAProxy routes to `db2`.
   - In Firefox at `http://10.0.9.248/node/add/article`, publish **"Written During DB1 Outage"** (Slots **B1–B4**).
   - Recover `db1`:
     ```bash
     /usr/local/bin/fail_drill_helper.sh db-primary-recover
     ```
   - Query `db1` directly to prove **"Written During DB1 Outage"** automatically synced back via IST and `wsrep_cluster_size = 3` (Slots **B5–B6**).
7. **DB Drill 2 — Disaster Recovery (`DROP TABLE` Replicated Across All 3 Nodes → Verified Backup Restore):**
   ```bash
   /usr/local/bin/fail_drill_helper.sh dr-simulate-drop
   ```
   Reload `http://10.0.9.248/` in Firefox to prove all content is restored and replicated across `db1`, `db2`, and `db3` (Slots **D10–D12**).

---

## Phase 6: Final Clean Shutdown (If Leaving Lab) (T+02:20 → T+02:30)

Always use `03_cluster_power.sh stop` on `overlord08` so `db1` shuts down **last** (`safe_to_bootstrap: 1` preserved):
```bash
cd ~/cmsc191-final-mission/automation/host
./03_cluster_power.sh stop
./03_cluster_power.sh status
```
