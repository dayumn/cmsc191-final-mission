# Pre-Flight Checklist — CMSC 191 Final Mission

> Use this **before** cloning the repo onto the lab computers and before touching
> `overlord08`. It captures (a) what has already been validated offline and
> (b) the go/no-go items that must be true on the lab machines.

---

## 0. Offline Validation (already done on the prep workstation)

| Check | Result |
| :--- | :--- |
| All shell scripts parse (`bash -n`) | ✅ 6/6 OK (`automation/host/*.sh`, `automation/scripts/*.sh`) |
| All Ansible YAML parses | ✅ 6/6 OK (playbooks + `group_vars/all.yml`) |
| Hard facts consistent across README / manuals / `group_vars` / inventory | ✅ VIP `10.0.9.248`, VRID `59`, private net `192.168.10.0/24`, web `.11/.12`, db `.21/.22/.23` |
| Secrets committed to git? | ✅ None (`secrets.yml`, keys, `*.tar.gz`, `*.vdi` are in `.gitignore`) |
| Manual topic coverage | ✅ Manual 1 = all 18 required topics; Manual 2 = all 16 |

---

## 1. Commit before you clone (IMPORTANT)

The working tree currently has **uncommitted refinements** across ~17 files
(idempotency fixes, handler flushing, Galera health-check user, `httpd -t`
validation, `settings.php` guard, etc.).

> If you deploy with `git clone`, only **committed** work travels. If these
> changes are the ones you want on the lab machines, **commit them first**
> (`git add -A && git commit`). If you copy the folder with `scp -r`, the working
> tree is copied as-is.

---

## 2. Bring these to the lab

- [ ] This whole `cmsc191-final-mission/` folder (committed, or copied).
- [ ] **`drupal-11.4.14.tar.gz`** downloaded ahead of time (the ICS LAN may not reach `ftp.drupal.org`):
      `curl -fLO https://ftp.drupal.org/files/projects/drupal-11.4.14.tar.gz`
      (verify the release actually exists on ftp.drupal.org before relying on it)
- [ ] Two small test images: `test-banner.png`, `failover-upload.png`.
- [ ] Base-image **root password** for `CMSC191.vdi` (needed once for `ssh-copy-id`).

---

## 3. On `overlord08` (VirtualBox host, `10.0.9.8`, user `jlpena1`)

- [ ] `VBoxManage --version` works (no root needed).
- [ ] Golden disk present: `ls -lh ~/Downloads/CMSC191.vdi`.
- [ ] Host has headroom: `free -h` shows **≥ 10 GiB free** (5 VMs × 2048 MB), `df -h "$HOME"` has space for 5 clones.
- [ ] Legacy Mission 04 VMs (`jlpena1_web`, `jlpena1_web2`, `jlpena1_db`) are **powered off** (or run `01_provision_vms.sh --stop-legacy`).
- [ ] Bridged host NIC is `enp3s0` (override with `BRIDGE_IFACE=...` if it differs).
- [ ] `VBoxManage list vms` / `list runningvms` captured for evidence slot **A1/W1/D1**.

## 4. On `jlpena1_drupal_web1` (Ansible control node)

- [ ] Base VM boots and gets a bridged DHCP IP (`10.0.9.x`).
- [ ] `dnf -y install ansible-core sshpass` succeeds (local mirror `10.0.9.18` reachable).
- [ ] `ansible --version` runs.
- [ ] You have `/root/secrets.yml` populated (generated per the runbook, `chmod 0600`) — **never screenshot or commit it**.

---

## 5. Known risks & mitigations

| Risk | Symptom | Mitigation |
| :--- | :--- | :--- |
| **Guest Additions missing** in base image | Bridged IP discovery loop times out → `PENDING` | Get IP from VM console / `ip -br addr`; or set IP manually in `bootstrap_hosts.ini`. `01_provision_vms.sh` relies on `guestproperty`. |
| RAM ceiling exceeded | Host thrashing / VMs killed | Stop legacy VMs first; 5×2048 MB = 10 GiB of 15 GiB. |
| Drupal tarball unreachable | Playbook 02 download fails | Ship `drupal-11.4.14.tar.gz` to `/root/` on web1 & web2 (already expected by `drupal_local_tarball`). |
| Old ansible-core | Unsupported module options | Check `ansible --version` before running; Fedora 44 mirror should have a recent core. |
| NIC naming differs | `enp0s8` not found | Confirm `ip -br addr` inside a VM: NIC1 → `enp0s3` (bridged), NIC2 → `enp0s8` (intnet). |
| `secrets.yml` leaked into evidence | Fails secret-hygiene requirement | Scrub before capturing; fake values in screenshots. |
| **VDI UUID conflict** | `clonemedium` fails: "hard disk ... already exists" | Golden image shares UUID with a registered legacy disk. Re-run `01_provision_vms.sh --stop-legacy --rekey-base` (only if `CMSC191.vdi` is not attached to a VM). |

---

## 6. Go / No-Go gate

Proceed to **Phase 1 (`01_provision_vms.sh --stop-legacy`)** only when:

- [ ] Repo changes are committed (or folder copied as-is).
- [ ] Drupal tarball + test images are in hand.
- [ ] `overlord08` has ≥ 10 GiB free and legacy VMs are off.
- [ ] Base-image root password is available.

Next: `LAB_EXECUTION_PLAYBOOK.md` (Phases 1–6) → `EVIDENCE_CAPTURE_CHECKLIST.md`.
