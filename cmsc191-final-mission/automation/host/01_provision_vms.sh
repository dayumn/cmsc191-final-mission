#!/usr/bin/env bash
# =============================================================================
# 01_provision_vms.sh — VirtualBox 5-Node Cluster Provisioner (overlord08)
# CMSC 191 Final Mission: Enterprise HA Drupal 11.4.14 Infrastructure
#
# Runs as non-root user (jlpena1) on the VirtualBox host (overlord08 / work02).
# Clones the golden Fedora Server 44 disk (/home/jlpena1/Downloads/CMSC191.vdi)
# into 5 isolated VMs (2 web + 3 Galera DB), attaches Bridged + Internal NICs,
# boots all VMs headlessly, and discovers their initial Bridged DHCP IPs.
#
# Usage:
#   ./01_provision_vms.sh [--stop-legacy] [--no-start] [--rekey-base]
#
# Environment Overrides:
#   USER_PREFIX   (default: jlpena1)
#   BASE_VDI      (default: $HOME/Downloads/CMSC191.vdi)
#   VM_BASE_DIR   (default: $HOME/VirtualBox VMs)
#   BRIDGE_IFACE  (default: enp3s0)
#   INTNET_NAME   (default: drupal-private-jlpena1)
# =============================================================================
set -euo pipefail

USER_PREFIX="${USER_PREFIX:-jlpena1}"
BASE_VDI="${BASE_VDI:-$HOME/Downloads/CMSC191.vdi}"
VM_BASE_DIR="${VM_BASE_DIR:-$HOME/VirtualBox VMs}"
BRIDGE_IFACE="${BRIDGE_IFACE:-enp3s0}"
INTNET_NAME="${INTNET_NAME:-drupal-private-${USER_PREFIX}}"

STOP_LEGACY=false
START_VMS=true
REKEY_BASE=false

for arg in "$@"; do
  case "$arg" in
    --stop-legacy) STOP_LEGACY=true ;;
    --no-start)    START_VMS=false ;;
    --rekey-base)  REKEY_BASE=true ;;
    -h|--help)
      sed -n '2,21p' "$0"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

# Format: "vm_name|ram_mb|vcpus|private_ip|role"
VMS=(
  "${USER_PREFIX}_drupal_web1|2048|2|192.168.10.11|web_primary"
  "${USER_PREFIX}_drupal_web2|2048|2|192.168.10.12|web_standby"
  "${USER_PREFIX}_drupal_db1|2048|1|192.168.10.21|db_galera_seed"
  "${USER_PREFIX}_drupal_db2|2048|1|192.168.10.22|db_galera_node2"
  "${USER_PREFIX}_drupal_db3|2048|1|192.168.10.23|db_galera_node3"
)

LEGACY_VMS=(
  "${USER_PREFIX}_web"
  "${USER_PREFIX}_web2"
  "${USER_PREFIX}_db"
)

log()  { printf '[%s] [INFO]  %s\n' "$(date '+%H:%M:%S')" "$*"; }
warn() { printf '[%s] [WARN]  %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
err()  { printf '[%s] [ERROR] %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }

require_prereqs() {
  if ! command -v VBoxManage >/dev/null 2>&1; then
    err "VBoxManage not found. Run this script on overlord08 (work02)."
    exit 1
  fi
  if [[ ! -f "$BASE_VDI" ]]; then
    err "Golden base disk not found at: $BASE_VDI"
    exit 1
  fi
  if ! ip link show "$BRIDGE_IFACE" >/dev/null 2>&1; then
    warn "Host interface '$BRIDGE_IFACE' not detected via 'ip link'. Verify BRIDGE_IFACE."
  fi
}

check_legacy_vms() {
  local running
  running="$(VBoxManage list runningvms)"
  for lvm in "${LEGACY_VMS[@]}"; do
    if grep -q "\"${lvm}\"" <<<"$running"; then
      if [[ "$STOP_LEGACY" == true ]]; then
        log "Gracefully powering off legacy Mission 04 VM: $lvm"
        VBoxManage controlvm "$lvm" acpipowerbutton || true
        for _ in $(seq 1 30); do
          if ! VBoxManage list runningvms | grep -q "\"${lvm}\""; then
            break
          fi
          sleep 2
        done
        if VBoxManage list runningvms | grep -q "\"${lvm}\""; then
          warn "Forcing poweroff on legacy VM: $lvm"
          VBoxManage controlvm "$lvm" poweroff || true
        fi
      else
        err "Legacy VM '$lvm' is still running! Re-run with --stop-legacy to protect overlord08's 15 GiB RAM ceiling."
        exit 1
      fi
    fi
  done
}

provision_vm() {
  local vm_name="$1"
  local ram_mb="$2"
  local vcpus="$3"
  local vm_dir="${VM_BASE_DIR}/${vm_name}"
  local target_vdi="${vm_dir}/${vm_name}.vdi"

  # 1. Register VM first (lets VirtualBox create $vm_dir cleanly without VERR_ALREADY_EXISTS)
  if VBoxManage list vms | grep -q "\"${vm_name}\""; then
    log "VM already registered: ${vm_name} (updating hardware parameters if powered off)"
  else
    log "Creating VirtualBox VM: ${vm_name} (${ram_mb} MB RAM, ${vcpus} vCPU)"
    VBoxManage createvm --name "$vm_name" --basefolder "$VM_BASE_DIR" --ostype Fedora_64 --register
  fi

  # 2. Clone golden VDI if not already present (idempotent)
  if [[ -f "$target_vdi" ]]; then
    log "Disk already exists for ${vm_name}: ${target_vdi} (skipping clone)"
  else
    log "Cloning golden VDI -> ${target_vdi} ..."
    if ! VBoxManage clonemedium disk "$BASE_VDI" "$target_vdi" --format VDI; then
      rm -f "$target_vdi"
      err "Clone failed. If VirtualBox reported that a hard-disk UUID already exists,"
      err "the golden base image shares a UUID with a still-registered disk (e.g. a"
      err "legacy Mission-04 VM). Re-run with --rekey-base (only if ${BASE_VDI} is"
      err "not attached to any VM)."
      exit 1
    fi
  fi

  if VBoxManage list runningvms | grep -q "\"${vm_name}\""; then
    warn "VM '${vm_name}' is currently running; skipping modifyvm/storageattach."
    return 0
  fi

  # 3. Configure CPU, RAM, Paravirtualization, ACPI, and NICs
  VBoxManage modifyvm "$vm_name" \
    --memory "$ram_mb" \
    --cpus "$vcpus" \
    --vram 16 \
    --acpi on \
    --ioapic on \
    --paravirtprovider kvm \
    --rtcuseutc on \
    --nic1 bridged \
    --bridgeadapter1 "$BRIDGE_IFACE" \
    --nictype1 82540EM \
    --nic2 intnet \
    --intnet2 "$INTNET_NAME" \
    --nictype2 82540EM

  # 4. Attach SATA controller and cloned VDI (idempotent check)
  if ! VBoxManage showvminfo "$vm_name" --machinereadable | grep -q 'storagecontrollername0="SATA"'; then
    VBoxManage storagectl "$vm_name" --name "SATA" --add sata --controller IntelAhci --portcount 2 --bootable on
  fi

  if VBoxManage showvminfo "$vm_name" --machinereadable | grep -qF "$target_vdi"; then
    log "Disk already attached to ${vm_name} (SATA port 0)."
  else
    VBoxManage storageattach "$vm_name" \
      --storagectl "SATA" \
      --port 0 \
      --device 0 \
      --type hdd \
      --medium "$target_vdi"
  fi

  log "Provisioned ${vm_name} successfully."
}

start_and_discover_ips() {
  for entry in "${VMS[@]}"; do
    IFS='|' read -r vm_name _ _ _ _ <<<"$entry"
    if VBoxManage list runningvms | grep -q "\"${vm_name}\""; then
      log "VM already running: ${vm_name}"
    else
      log "Starting ${vm_name} headlessly..."
      VBoxManage startvm "$vm_name" --type headless
    fi
  done

  log "Waiting for Fedora Guest Additions to report DHCP bridged IPs (up to 150s)..."
  local deadline=$((SECONDS + 150))
  declare -A VM_IPS

  while (( SECONDS < deadline )); do
    local pending=0
    for entry in "${VMS[@]}"; do
      IFS='|' read -r vm_name _ _ _ _ <<<"$entry"
      if [[ -z "${VM_IPS[$vm_name]:-}" ]]; then
        local raw
        raw="$(VBoxManage guestproperty get "$vm_name" "/VirtualBox/GuestInfo/Net/0/V4/IP" 2>/dev/null || true)"
        if [[ "$raw" == Value:* ]]; then
          local ip_val="${raw#Value: }"
          if [[ "$ip_val" =~ ^10\.0\.9\.[0-9]+$ ]]; then
            VM_IPS[$vm_name]="$ip_val"
            log "Discovered ${vm_name} bridged IP: ${ip_val}"
          else
            pending=$((pending + 1))
          fi
        else
          pending=$((pending + 1))
        fi
      fi
    done
    (( pending == 0 )) && break
    sleep 5
  done

  echo ""
  echo "================================================================================"
  echo " 5-NODE CLUSTER PROVISIONING SUMMARY (Internal Net: ${INTNET_NAME})"
  echo "================================================================================"
  printf "%-24s %-16s %-16s %-8s %-6s\n" "VM Name" "Bridged IP" "Private IP" "RAM" "vCPU"
  echo "--------------------------------------------------------------------------------"
  for entry in "${VMS[@]}"; do
    IFS='|' read -r vm_name ram_mb vcpus priv_ip _ <<<"$entry"
    printf "%-24s %-16s %-16s %-8s %-6s\n" \
      "$vm_name" "${VM_IPS[$vm_name]:-PENDING}" "$priv_ip" "${ram_mb}MB" "$vcpus"
  done
  echo "================================================================================"
  echo ""
  echo "Next step: Copy automation/ to ${USER_PREFIX}_drupal_web1:/root/cmsc191-automation (${VM_IPS[${USER_PREFIX}_drupal_web1]:-<web1-ip>}),"
  echo "create inventory/bootstrap_hosts.ini with the bridged IPs above, and run Playbook 00."
}

main() {
  require_prereqs
  if [[ "$REKEY_BASE" == true ]]; then
    log "Re-keying golden base image to a fresh UUID: ${BASE_VDI}"
    VBoxManage internalcommands sethduuid "$BASE_VDI"
  fi
  check_legacy_vms
  log "Starting 5-node VirtualBox provisioning using golden disk: $BASE_VDI"
  for entry in "${VMS[@]}"; do
    IFS='|' read -r vm_name ram_mb vcpus _ _ <<<"$entry"
    provision_vm "$vm_name" "$ram_mb" "$vcpus"
  done
  if [[ "$START_VMS" == true ]]; then
    start_and_discover_ips
  else
    log "Provisioning complete (--no-start specified; VMs left powered off)."
  fi
}

main
