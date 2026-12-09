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

## Phase 2+ (pending)
_Fill in as we go: bootstrap identity → Galera → web stack → Drupal installer → backups → detach → drills._
