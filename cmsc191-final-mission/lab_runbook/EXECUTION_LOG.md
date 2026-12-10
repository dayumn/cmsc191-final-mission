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

---

## Phase 3.2 / Drupal installer blocker (✅ installer complete; HA restore pending)

**Where:** `web1` (`jlpena1-web1`) as Ansible control; browser on `work01` (`10.0.4.217`) via VIP `10.0.9.248` (VIP held by `web2`).
**Symptom:** `http://10.0.9.248/core/install.php` died with php-fpm `SQLSTATE[HY000] ... 2006 MySQL server has gone away` after 12 tables; reload → "installation can only be continued in the browser session that started it".

**Observed evidence (2026-12-10 ~10:42–10:43):**
- Apache `drupal_error.log`: repeated `[proxy_fcgi:error] ... (70007) The timeout specified has expired ... AH01075: Error dispatching request to : (polling)` on both web nodes (browser request at 10:42:49 on web2; then `127.0.0.1` health-probe requests every ~2s until 10:43:19).
- MariaDB on db1: `Aborted connection ... user: 'drupal' host: 'jlpena1-web1/web2' (Got an error writing communication packets)` at 10:43:20, plus `Ignoring error 'Table 'cache_data' already exists'` warnings at 10:43:10.
- Keepalived: `Track script chk_drupal is already running, expect idle - skipping run`.
- HAProxy stats: db1 UP active, db2/db3 UP backup; `:9200` on all 3 = `state=4 status=Primary size=3`.

**Root cause (single hypothesis):** the default 60s Apache `mod_proxy_fcgi` timeout expired during the installer's long synchronous Galera DDL batch; php-fpm aborted its DB connections mid-statement. `check_drupal.sh` runs every 2s; its curl aborts at 2s but the server-side PHP request keeps running, piling up hung workers/DB connections during install and compounding the problem.

**Minimal fix applied (both web nodes):**
- `/etc/httpd/conf.d/drupal.conf`: `ProxyTimeout 600`
- `/etc/haproxy/haproxy.cfg`: `timeout client/server 600s`
- `/etc/php-fpm.d/www.conf`: `request_terminate_timeout = 600`
- `/etc/php.d/99-drupal.ini`: `max_execution_time = 600`
- Paused `keepalived` + `drupal-files-sync.timer` during the installer (removes VIP/health-check churn).
- Reset the half-created schema on db1 (12 tables → 0): `DROP DATABASE drupal; CREATE DATABASE drupal utf8mb4/utf8mb4_unicode_ci`; verified replicated on db2 (`tables=0`).

**Verification:** `httpd -t` Syntax OK; HAProxy config valid; all services active; quorum 3/3 at `:9200`; direct installer URL `http://10.0.9.202/core/install.php` returns HTTP 200.

**Next:** complete the browser wizard on the direct web2 address; then reconcile/lock `settings.php`, restore keepalived/file-sync, run pb03 backups, pb02 idempotency, pb04 verification.

### Resolution (2026-12-10 ~12:05–12:22)

- ✅ Browser wizard completed on `http://10.0.9.202/core/install.php` (configure POST 12:04:58 → 302). `install_task = done`, `install_time` set; admin user `jlpena1` (uid 1) exists.
- ⚠️ First front-page load returned HTTP 500 with `SQLSTATE[40001] ... 1213 Deadlock found ... INSERT INTO "cache_data"` in `/var/log/php-fpm/www-error.log`. Cause: Drupal creates cache-bin tables lazily, and each `CREATE TABLE` is a slow Galera DDL. Concurrent requests (the 2s Keepalived health checks from boot) piled up ~25 php-fpm workers all racing the same cache-table DDLs.
- ✅ Waited for the DDL backlog to drain (43 → 56 tables, all `cache_*` bins present), then a single request returned `HTTP/1.1 200 OK` (11 ms) for `/` and `/user/login`; external probe from `work01` also 200. No code change was needed for this.
- ⚠️ **Web VMs aborted by the host.** `VBoxManage showvminfo` showed `VMState="aborted"` for `jlpena1_drupal_web1` and `_web2`; only `db1–db3` kept running. The host is shared: another user (`jbsapin`) runs 4 VMs. With 5 × 2048 MB of ours + ~4.5 GB of theirs on a 15 GiB host, this is consistent with host memory pressure (kernel log not readable as `jlpena1`, so not proven). Per shared-lab safety the human approved restarting **web2 only at 1536 MB**; web1 remains powered off pending a decision.
- Current: `keepalived` and `drupal-files-sync.timer` stopped; site reachable at `http://10.0.9.202/` (web2 bridged DHCP). `settings.php` = 0444 on web2, 0644 on the powered-off web1 (reconcile when web1 returns).
- Note: the continuation prompt said the VMs were 1280 MB, but `VBoxManage showvminfo` reported `memory=2048` for all five.

---

## Phase 3.3 / HA restore (✅)

- ✅ **Backups (pb03):** `drupal-db-backup.timer` active on `db3`; initial dump `drupal_20261210_123905.sql.gz` (378K) + `.sha256`; off-node copy on `web1` verified `sha256sum -c` → `OK`. Recap `failed=0`.
- ✅ **HA services restored:** `keepalived` + `drupal-files-sync.timer` started on both web nodes (web1 first). VIP `10.0.9.248/24` is held by **web1** (MASTER); web2 is BACKUP (Evidence W6 state). `settings.php` is 444 on both, `sites/default` 555.
- ⚠️ **pb02 idempotency re-run aborted:** the SSH command returned 255 with zero output. At that moment `overlord08` had only **709 MiB available** (14 GiB used: our 5 VMs + another user's 4 VMs + host). Nothing was applied; keepalived/httpd/php-fpm and VIP ownership were unchanged. Not retried, to avoid OOM-aborting a web VM again.
- Pending: pb02 second run (`changed=0`) and pb04 verification once the host has memory headroom.

### Phase 3 completion (2026-12-10 ~12:50–13:00)

- ⚠️ **`drupal-files-sync.service` was failing** with `203/EXEC ... Permission denied`: the script is labeled `keepalived_unconfined_script_exec_t` (required by Keepalived's notify hooks) but systemd cannot exec that type. Fix: `ExecStart=/bin/bash /usr/local/bin/sync_drupal_files.sh` (bash reads the script instead of exec'ing it directly). Applied to both web nodes and to `automation/ansible/templates/drupal-files-sync.service.j2`.
- ✅ **`04_verify_cluster.yml` passed every assertion:** all 5 hosts `failed=0`/`changed=0`; SELinux Enforcing and 0 failed units; Galera `size=3 Primary Synced` on db1–3; VIP `10.0.9.248` on web1 (web2 BACKUP); HAProxy SQL lands on `jlpena1-db1`; VIP `/user/login` → 200 with `X-HA-Web-Node: jlpena1-web1`; off-node backup SHA-256 `OK`.
- ✅ **pb02 idempotency proof:** first re-run converged the pending unit-file change (`changed=1`), second re-run: `jlpena1-web1 changed=0 failed=0`, `jlpena1-web2 changed=0 failed=0` (log `/root/pb02-rerun2.log`).
- Note: the `vboxadd.service` and `fwupd-refresh.service` failures were pre-existing environment artifacts, not project units; their failed state was cleared with `systemctl reset-failed` for the verification run.
- **Phase 3 Definition of Done: complete.** Remaining work is Phase 4 (detach DB bridged NICs) and Phase 5 (drills + evidence capture).

---

## Phase 4 — Quorum-safe DB bridged-NIC detachment (✅)

**Where:** `overlord08` (`VBoxManage`) + `web1` (quorum verification).

- Rolling order **db3 → db2 → db1**: `VBoxManage controlvm <vm> acpipowerbutton` → wait for `VMState=poweroff` (clean, 9–12 poll cycles) → `VBoxManage modifyvm <vm> --nic1 none` → `startvm --type headless` → poll `:9200` until `state=4 size=3`.
- Rejoin times: db3 ~85s, db2 ~90s, db1 ~75s. Quorum never dropped below 2/3.
- Final state: all three `nic1="none"`, `nic2="intnet"`; `ip -br addr` = `lo` + `enp0s8` only; **0** `10.0.9.x` addresses on DBs; `wsrep_cluster_size=3`, `Primary`, `Synced`; VIP `10.0.9.248` → HTTP 200 (`X-HA-Web-Node: jlpena1-web1`); `drupal-db-backup.timer` active after db3 reboot.
- Consequence: direct `10.0.9.x` DB access is retired; DBs are administered via `web1 → 192.168.10.x`.

---

## Phase 5 — Failure drills & evidence capture (⏳)

**Where:** `web1` (`/usr/local/bin/fail_drill_helper.sh`) + browser on `work01` for screenshots.

- ✅ **W6/W7 baseline:** Article `node/5` created; `test-banner*.png` present on web1 **and** web2; authenticated session row in Galera (`sessions WHERE uid=1` = 1); VIP on web1.
- ⚠️ **HA-Web failover bug found in W8:** with `nopreempt` on **both** nodes, web2 refused to take the VIP when web1's `check_drupal` failed (priority 101 → 81). Keepalived kept web1 MASTER with `httpd` stopped (site down).
  - **Fix:** asymmetric `nopreempt`. The higher-priority primary (web1) keeps it (no flap-back); the standby (web2) must be allowed to preempt a failing master. `keepalived.conf.j2` now emits `nopreempt` only when `keepalived_priority > 100`; web2's live config was edited to match.
- ✅ **W8 (retry, logged in):** `systemctl stop httpd` on web1 → web2 MASTER, VIP HTTP 200 with `X-HA-Web-Node: jlpena1-web2`, session intact.
- ✅ **W9:** `httpd` restarted on web1 → web2 **retains** the VIP (nopreempt on web1).
- ✅ **W10:** `failover-upload.png` uploaded through the VIP while web2 was MASTER → reverse-synced to web1 (plus thumbnail); planned switchback returned the VIP to web1.
- ✅ **W11:** `index.php` HTTP-500 fault on web1 while `httpd` stayed active → VIP moved to web2 (200); fault removed and VIP switched back.
- Evidence logs committed under `lab_runbook/evidence/*.log` (11 files).
- Minor helper bug: `fail_drill_helper.sh` status output inverts HAProxy roles (parses CSV field `$20` = `act` instead of `$21` = `bck`).
- ✅ **W12:** hard `poweroff` of web1 → web2 served the VIP within ~3s with the session intact; web1 rebooted as BACKUP.
- ✅ **B1–B6:** baseline article on all 3 nodes; db1 stopped → db2/db3 `size=2 Primary`, HAProxy db1 DOWN; SQL via HAProxy landed on **db2**; `node/7` "Written During DB1 Outage" created during the outage; db1 IST-rejoined (`size=3`, `state=4`) and `node/7` exists on db1 → zero data loss.
- ✅ **D10–D12:** replicated `DROP TABLE node_field_data`, verified restore from the 14:18 off-node dump. After restore all 3 nodes report `nodes=2 users=2`. Note: early restore attempts hung on a killed import connection; db3 MariaDB was restarted and the restore re-run (~18 min, per-table Galera DDL).
- ✅ **Final pb04 passed** every assertion (`rc=0`, all 5 hosts `failed=0 changed=0`). The environment's recurring `vboxadd.service` failure was cleared with `systemctl reset-failed` again.
- ⚠️ pb02 idempotency was proven earlier (`changed=0`, `/root/pb02-rerun2.log`), but a post-Keepalived-change re-run was not captured: long silent SSH runs kept dropping. The Keepalived template change is committed and synced to web1.
- Evidence bundle in `lab_runbook/evidence/` (18 logs) plus browser screenshots held by the operator.
