#!/usr/bin/env bash
# =============================================================================
# 02_detach_db_bridged.sh — Quorum-Safe Rolling Bridged NIC Detachment (overlord08)
# CMSC 191 Final Mission: Enterprise HA Drupal 11.4.14 Infrastructure
#
# Detaches temporary bridged NIC 1 (--nic1 none) from the 3 MariaDB Galera VMs
# ONE NODE AT A TIME (db3 -> db2 -> db1) so the cluster never drops below 2/3
# quorum and Drupal experiences ZERO database downtime.
#
# Also supports --reattach <vm_name> for emergency out-of-band maintenance.
#
# Usage:
#   ./02_detach_db_bridged.sh [--auto-wait-seconds 45] [--check-host user@web1-ip]
#   ./02_detach_db_bridged.sh --reattach jlpena1_drupal_db1
#
# --check-host lets the script poll each rejoining node's HTTP :9200 probe
# (through web1) until it reports Synced, instead of a blind fixed sleep.
# Without it, the script requires interactive confirmation and refuses to
# run non-interactively (never detach a node blind).
# =============================================================================
set -euo pipefail

USER_PREFIX="${USER_PREFIX:-jlpena1}"
BRIDGE_IFACE="${BRIDGE_IFACE:-enp3s0}"
WAIT_REJOIN_SEC=90
REATTACH_VM=""
CHECK_HOST=""
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=4 -o StrictHostKeyChecking=no"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --auto-wait-seconds)
      WAIT_REJOIN_SEC="$2"
      shift 2
      ;;
    --check-host)
      CHECK_HOST="$2"
      shift 2
      ;;
    --reattach)
      REATTACH_VM="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

DB_VMS=(
  "${USER_PREFIX}_drupal_db3"
  "${USER_PREFIX}_drupal_db2"
  "${USER_PREFIX}_drupal_db1"
)

# Private-network address per DB VM, used by the :9200 rejoin poll.
# (case-based map keeps it portable to bash 3.2 as well as Fedora bash 5.)
db_private_ip() {
  case "$1" in
    *_drupal_db1) echo "192.168.10.21" ;;
    *_drupal_db2) echo "192.168.10.22" ;;
    *_drupal_db3) echo "192.168.10.23" ;;
    *)            echo "" ;;
  esac
}

log()  { printf '[%s] [INFO]  %s\n' "$(date '+%H:%M:%S')" "$*"; }
warn() { printf '[%s] [WARN]  %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
err()  { printf '[%s] [ERROR] %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }

graceful_poweroff() {
  local vm="$1"
  if ! VBoxManage list runningvms | grep -q "\"${vm}\""; then
    log "${vm} is already powered off."
    return 0
  fi
  log "Sending ACPI shutdown to ${vm}..."
  VBoxManage controlvm "$vm" acpipowerbutton
  for _ in $(seq 1 45); do
    if ! VBoxManage list runningvms | grep -q "\"${vm}\""; then
      log "${vm} powered off cleanly."
      return 0
    fi
    sleep 2
  done
  err "${vm} did not power off cleanly within 90s. Aborting to protect InnoDB/Galera state."
  exit 1
}

verify_two_peers_running() {
  local target="$1"
  local running
  running="$(VBoxManage list runningvms)"
  local peers_up=0
  for vm in "${DB_VMS[@]}"; do
    [[ "$vm" == "$target" ]] && continue
    if grep -q "\"${vm}\"" <<<"$running"; then
      peers_up=$((peers_up + 1))
    fi
  done
  if (( peers_up < 2 )); then
    err "Refusing to stop ${target}: fewer than 2 peer DB VMs are running (quorum would be lost!)."
    exit 1
  fi
}

detach_single_db() {
  local vm="$1"
  log "------------------------------------------------------------------"
  log "Rolling NIC1 detachment for: ${vm}"
  log "------------------------------------------------------------------"

  # Check if already detached
  if VBoxManage showvminfo "$vm" --machinereadable | grep -q '^nic1="none"'; then
    log "${vm} already has --nic1 none. Skipping."
    return 0
  fi

  verify_two_peers_running "$vm"
  graceful_poweroff "$vm"

  log "Detaching bridged adapter (NIC 1) from ${vm}..."
  VBoxManage modifyvm "$vm" --nic1 none

  log "Verifying NIC configuration for ${vm}:"
  VBoxManage showvminfo "$vm" | grep -E "NIC [12]:"

  log "Starting ${vm} headlessly (internal network enp0s8 only)..."
  VBoxManage startvm "$vm" --type headless

  wait_for_galera_synced "$vm"
}

reattach_single_db() {
  local vm="$1"
  log "Reattaching temporary bridged NIC 1 (${BRIDGE_IFACE}) to ${vm}..."
  graceful_poweroff "$vm"
  VBoxManage modifyvm "$vm" --nic1 bridged --bridgeadapter1 "$BRIDGE_IFACE" --nictype1 82540EM
  VBoxManage showvminfo "$vm" | grep -E "NIC [12]:"
  VBoxManage startvm "$vm" --type headless
  log "${vm} restarted with bridged NIC 1 attached."
}

wait_for_galera_synced() {
  local vm="$1"
  local ip
  ip="$(db_private_ip "$vm")"

  if [[ -n "$CHECK_HOST" ]]; then
    if [[ -z "$ip" ]]; then
      err "No private IP mapped for ${vm}; cannot poll Galera state."
      exit 1
    fi
    local deadline=$((SECONDS + WAIT_REJOIN_SEC))
    local code="none"
    log "Polling ${vm} (${ip}:9200) for Synced via ${CHECK_HOST} (up to ${WAIT_REJOIN_SEC}s)..."
    while (( SECONDS < deadline )); do
      code="$(ssh $SSH_OPTS "$CHECK_HOST" \
        "curl -s -o /dev/null -w '%{http_code}' --max-time 2 http://${ip}:9200/" 2>/dev/null || true)"
      code="${code:-none}"
      if [[ "$code" == "200" ]]; then
        log "${vm} reports HTTP 200 (Synced). Safe to continue."
        return 0
      fi
      sleep 5
    done
    err "${vm} did not report Synced within ${WAIT_REJOIN_SEC}s (last HTTP ${code})."
    err "Aborting before detaching the next node to protect Galera quorum."
    exit 1
  fi

  # No automated verification path: never proceed blind.
  if [[ ! -t 0 ]]; then
    err "Refusing to continue non-interactively without a verification path."
    err "Re-run with --check-host <user@web1-bridged-ip>, or interactively to confirm manually."
    exit 1
  fi
  echo ""
  echo ">>> VERIFICATION GATE: On web1, confirm wsrep_cluster_size = 3 before continuing:"
  echo "    ssh root@192.168.10.21 \"mariadb -e \\\"SHOW STATUS LIKE 'wsrep_cluster_size';\\\"\""
  read -r -p "Press [Enter] once ${vm} has rejoined as Synced (3/3), or Ctrl+C to abort... " _
}

main() {
  if ! command -v VBoxManage >/dev/null 2>&1; then
    err "VBoxManage not found."
    exit 1
  fi

  if [[ -n "$REATTACH_VM" ]]; then
    reattach_single_db "$REATTACH_VM"
    exit 0
  fi

  log "Starting quorum-safe rolling bridged NIC detachment (db3 -> db2 -> db1)..."
  for vm in "${DB_VMS[@]}"; do
    detach_single_db "$vm"
  done

  echo ""
  log "All 3 Galera DB VMs are now isolated to internal network only (--nic1 none)."
  log "Administrative access to db1-db3 is now exclusively via SSH jump through web1/web2."
}

main
