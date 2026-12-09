# Execution Log — CMSC 191 Final Mission

> Living record of where we are. Update after every step: **Phase/Step · where it runs ·
> command · expected output · actual output · edge cases · status**.
> Legend: ⏳ running · ✅ done · ⚠️ issue · ⛔ blocked.

## Where things run (never mix these up)

| Context | Prompt looks like | Role |
| :--- | :--- | :--- |
| **work01** | `<user>@work01:~/Desktop$` | Desktop/browser + copy the repo to the host |
| **overlord08** | `jlpena1@overlord08:~$` | VirtualBox host — all `VBoxManage` / `automation/host/*.sh` |
| **web1** | `root@jlpena1-web1:~#` | Ansible control node + primary web node |
| **db1/2/3** | `root@jlpena1-dbN:~#` | Galera nodes (reached via SSH jump from web1) |

---

## Phase 0/1 — Provisioning 5 VMs on overlord08

**Where:** work01 (copy) → overlord08 (run)
**Command:**
```bash
cd ~/cmsc191-final-mission/automation/host && ./01_provision_vms.sh --stop-legacy
```
**Expected:** `Virtual machine ... created and registered` ×5, then after ~150s a summary table:
```
VM Name | Bridged IP | Private IP | RAM | vCPU
jlpena1_drupal_web1 | 10.0.9.x | 192.168.10.11 | 2048MB | 2
...
```
**Actual:**
- ⚠️ First run failed at `clonemedium`: `Cannot register the hard disk '/home/jlpena1/Downloads/CMSC191.vdi' ... because a hard disk '/home/jlpena1/VirtualBox VMs/jlpena1_db/jlpena1_db.vdi' with UUID {a7167436-...} already exists`.
- Cause: golden `CMSC191.vdi` shares a disk UUID with the still-registered legacy Mission-04 DB disk. `--stop-legacy` powers it off but does not unregister it.
- Fix applied: `VBoxManage internalcommands sethduuid "$HOME/Downloads/CMSC191.vdi"` then re-ran.
- Script hardened: `--rekey-base` flag + actionable error message on clone failure.
- ✅ Status: re-run succeeded — all 5 VMs cloned, registered, and started.
- ⚠️ Summary table showed `PENDING` for all bridged IPs: the 150s discovery window closed before the guests reported their DHCP address. Re-polling `guestproperty` returned them (see below). Not fatal.

**Edge cases:**
- Bridged IPs show `PENDING` → re-poll `guestproperty` after boot, or read IPs from each VM console.
- `enp3s0` not the bridge → `BRIDGE_IFACE=<iface> ./01_provision_vms.sh ...`.
- Re-run is safe: existing VMs/disks are skipped (attach guard added).

**Recorded bridged IPs (Phase 2 inputs):**
```
WEB1_BRIDGED = 10.0.9.133
WEB2_BRIDGED = 10.0.9.134
DB1_BRIDGED  = 10.0.9.130
DB2_BRIDGED  = 10.0.9.131
DB3_BRIDGED  = 10.0.9.129
```

**Phase 1 verification (on overlord08) — ✅ CLOSED:**
- `runningvms` = exactly the 5 `jlpena1_drupal_*` VMs
- legacy `jlpena1_web` / `jlpena1_web2` / `jlpena1_db` registered but **powered off**
- `intnets` includes `drupal-private-jlpena1`
- all 5 VMs: `nic1=bridged/enp3s0`, `nic2=intnet/drupal-private-jlpena1`
- bridged IPs discovered; Guest Additions present (`OS/Product=Linux`, `Net/0/Name=enp0s3`)
- ⚠️ memory: 10 GiB used / 4.8 GiB available of 15 GiB (expected with 5 VMs)

---

## Phase 2 — Ansible control plane & identity bootstrap

**Where:** overlord08 (stage) → web1 (run)

- ✅ **2.1** automation staged at `/root/cmsc191-automation` (`ansible host scripts`).
- ⚠️ Drupal tarball not pre-staged; `ftp.drupal.org/.../drupal-11.4.14.tar.gz` returns `HTTP/2 200` → download to web1 + web2.
- ✅ **2.2** `ansible-core 2.20.7` + `sshpass` installed; root `ed25519` key trusted by web2/db1/db2/db3 (verified `ssh ... hostname` → `localhost.localdomain`, no password prompt; `.130` needed a password retry but succeeded).
- ✅ **2.3** `secrets.yml` (mode 0600) + `bootstrap_hosts.ini` created; bootstrap `ansible all -m ping` = 5× pong.
- ⚠️ **2.4** first Playbook 00 run failed: `'private_interface' is undefined` → `group_vars/` was beside neither the inventory nor the playbook, so Ansible never auto-loaded it. Follow-on: `ansible all -m ping` timed out on `192.168.10.x` because the private IPs were never configured.
- Fix: moved `ansible/group_vars/` → `ansible/inventory/group_vars/` (repo + web1); re-ran Playbook 00 → `failed=0 unreachable=0` on all 5, and `ansible all -m ping` = 5× pong over `192.168.10.x`. ✅ **Phase 2 CLOSED.**
- Note: DNF mirror probe printed `rc=22` (non-fatal); `dnf` itself worked.

## Phase 3 — Deploy Galera HA-DB, HA-Web stack, backups

**Where:** web1 (Ansible control), driving db1–db3 and web1/web2.

- ✅ **3.1** pb01 succeeded: db1 bootstrapped → db2 → db3 joined; `:9200` probes `state=4 Primary size=3`; recap `failed=0`.
  - ⚠️ First run failed at 1B (`wsrep_local_state` never 4). Root cause: Fedora's `/etc/my.cnf.d/galera.cnf` (`wsrep_on=0`, `bind-address=0.0.0.0`) is included **after** `60-galera.cnf`, overriding it. Fixed by renaming it to `galera.cnf.disabled` (playbook fix `e53edce`; applied by hand on db1–db3 for this run). Documented in Manual 2 §16.
  - Note: `ssh host mariadb -e "SHOW ..."` prints the client help because the quotes are stripped; use `curl http://192.168.10.2X:9200/` or wrap the whole remote command in quotes.

**Screenshot / evidence schedule (Phase 3+):**
- **After 3.1 (pb01):** PLAY RECAP (A3); on db1 `mariadb --version` + `rpm -q mariadb-server-galera galera` (D3); `wsrep_cluster_size/status/state` ×3 (D4); `SELECT User,Host FROM mysql.user` (D5); `firewall-cmd --list-rich-rules` + `semanage port -l | grep mysqld` (D6).
- **After 3.2 (pb02):** PLAY RECAP; `httpd -v; php -v; php -m` + `systemctl is-active httpd php-fpm` (W3); `getenforce` + `getsebool` (W4); HAProxy `:8404/stats` (D8); `ip -4 addr show enp0s3` on both + `curl -I http://10.0.9.248/user/login` (W6).
- **Drupal installer (browser):** install screens + `/admin/reports/status` (W5).
- **After 3.3 (backups):** `systemctl list-timers drupal-db-backup.timer` + `sha256sum -c` on web1 (D9).
- **Idempotency re-run pb02** (A4); **pb04 verify** (A5).
- **Detach NIC** (D7); **drills** W8–W12, B1–B6, D10–D12 (browser + terminal).
- Keep full logs: `ansible-playbook ... 2>&1 | tee /root/evidence/pb01.log`.
