#!/usr/bin/env bash
# =============================================================================
# 03_cluster_power.sh — Ordered Power & Inspection Helper (overlord08)
# CMSC 191 Final Mission: Enterprise HA Drupal 11.4.14 Infrastructure
#
# Usage:
#   ./03_cluster_power.sh status       # Show power state, RAM/CPU, and bridged IPs
#   ./03_cluster_power.sh start        # Start DB nodes first, then web nodes
#   ./03_cluster_power.sh stop         # Graceful shutdown: web2, web1, db3, db2, db1 (db1 LAST!)
#   ./03_cluster_power.sh stop-legacy  # Power off Mission 04 VMs to free RAM
# =============================================================================
set -euo pipefail

USER_PREFIX="${USER_PREFIX:-jlpena1}"

WEB_VMS=(
  "${USER_PREFIX}_drupal_web1"
  "${USER_PREFIX}_drupal_web2"
)
# Shutdown order ensures db1 shuts down LAST so safe_to_bootstrap=1 stays on db1
DB_START_ORDER=(
  "${USER_PREFIX}_drupal_db1"
  "${USER_PREFIX}_drupal_db2"
  "${USER_PREFIX}_drupal_db3"
)
DB_STOP_ORDER=(
  "${USER_PREFIX}_drupal_db3"
  "${USER_PREFIX}_drupal_db2"
  "${USER_PREFIX}_drupal_db1"
)
ALL_VMS=("${WEB_VMS[@]}" "${DB_START_ORDER[@]}")
LEGACY_VMS=("${USER_PREFIX}_web" "${USER_PREFIX}_web2" "${USER_PREFIX}_db")

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

graceful_stop() {
  local vm="$1"
  if ! VBoxManage list runningvms | grep -q "\"${vm}\""; then
    log "Already off: ${vm}"
    return 0
  fi
  log "ACPI shutdown -> ${vm}"
  VBoxManage controlvm "$vm" acpipowerbutton
  for _ in $(seq 1 40); do
    if ! VBoxManage list runningvms | grep -q "\"${vm}\""; then
      log "Stopped cleanly: ${vm}"
      return 0
    fi
    sleep 2
  done
  log "WARNING: ${vm} timed out; issuing hard poweroff."
  VBoxManage controlvm "$vm" poweroff
}

cmd_status() {
  local running
  running="$(VBoxManage list runningvms)"
  printf "\n%-24s %-10s %-16s %-18s\n" "VM Name" "State" "NIC1 Mode" "Bridged IP"
  echo "------------------------------------------------------------------------"
  for vm in "${ALL_VMS[@]}"; do
    if ! VBoxManage list vms | grep -q "\"${vm}\""; then
      printf "%-24s %-10s %-16s %-18s\n" "$vm" "MISSING" "-" "-"
      continue
    fi
    local state="OFF"
    grep -q "\"${vm}\"" <<<"$running" && state="RUNNING"
    local nic1
    nic1="$(VBoxManage showvminfo "$vm" --machinereadable | awk -F= '/^nic1=/{gsub(/"/,"",$2); print $2}')"
    local ip="n/a"
    if [[ "$state" == "RUNNING" && "$nic1" == "bridged" ]]; then
      local raw
      raw="$(VBoxManage guestproperty get "$vm" "/VirtualBox/GuestInfo/Net/0/V4/IP" 2>/dev/null || true)"
      [[ "$raw" == Value:* ]] && ip="${raw#Value: }"
    fi
    printf "%-24s %-10s %-16s %-18s\n" "$vm" "$state" "$nic1" "$ip"
  done
  echo ""
}

cmd_start() {
  log "Starting database VMs (db1 -> db2 -> db3)..."
  for vm in "${DB_START_ORDER[@]}"; do
    if ! VBoxManage list runningvms | grep -q "\"${vm}\""; then
      VBoxManage startvm "$vm" --type headless
      sleep 4
    fi
  done
  log "Starting web VMs (web1 -> web2)..."
  for vm in "${WEB_VMS[@]}"; do
    if ! VBoxManage list runningvms | grep -q "\"${vm}\""; then
      VBoxManage startvm "$vm" --type headless
      sleep 3
    fi
  done
  echo ""
  log "NOTE: After a full cold shutdown of all 3 DB nodes, SSH to web1 -> db1 and run:"
  log "      galera_new_cluster"
  log "      Then start mariadb on db2 and db3: systemctl start mariadb"
  cmd_status
}

cmd_stop() {
  log "Gracefully stopping web VMs first (stops incoming writes)..."
  graceful_stop "${USER_PREFIX}_drupal_web2"
  graceful_stop "${USER_PREFIX}_drupal_web1"
  log "Gracefully stopping Galera DB VMs in reverse order (db3 -> db2 -> db1 LAST)..."
  for vm in "${DB_STOP_ORDER[@]}"; do
    graceful_stop "$vm"
    sleep 3
  done
  log "Full cluster shutdown complete. db1 was stopped last (safe_to_bootstrap=1)."
}

cmd_stop_legacy() {
  for vm in "${LEGACY_VMS[@]}"; do
    if VBoxManage list vms | grep -q "\"${vm}\""; then
      graceful_stop "$vm"
    fi
  done
}

case "${1:-status}" in
  status)      cmd_status ;;
  start)       cmd_start ;;
  stop)        cmd_stop ;;
  stop-legacy) cmd_stop_legacy ;;
  *)
    echo "Usage: $0 {status|start|stop|stop-legacy}" >&2
    exit 1
    ;;
esac
