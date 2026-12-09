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
- Script hardened (commit pending): `--rekey-base` flag + actionable error message on clone failure.
- ⏳ Status: re-run in progress (VMs cloning/booting) — awaiting summary table.

**Edge cases:**
- Bridged IPs show `PENDING` → Guest Additions missing in base image; read IPs from each VM console.
- `enp3s0` not the bridge → `BRIDGE_IFACE=<iface> ./01_provision_vms.sh ...`.
- Re-run is safe: existing VMs/disks are skipped (attach guard added).

**Record the 5 bridged IPs here (needed for Phase 2):**
```
WEB1_BRIDGED = 10.0.9.___
WEB2_BRIDGED = 10.0.9.___
DB1_BRIDGED  = 10.0.9.___
DB2_BRIDGED  = 10.0.9.___
DB3_BRIDGED  = 10.0.9.___
```

---

## Phase 2+ (pending)
_Fill in as we go: bootstrap identity → Galera → web stack → Drupal installer → backups → detach → drills._
