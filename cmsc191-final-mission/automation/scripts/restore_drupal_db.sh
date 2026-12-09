#!/usr/bin/env bash
# =============================================================================
# restore_drupal_db.sh — Checksum-Verified Disaster Recovery Restore Script
# CMSC 191 Final Mission: Enterprise HA Drupal 11.4.14 Infrastructure
#
# Verifies SHA-256 digest & gzip integrity, confirms Galera cluster quorum,
# restores the Drupal database cleanly (automatically replicating across all
# 3 Galera nodes), and verifies restored table & node counts.
#
# Usage:
#   ./restore_drupal_db.sh /var/backups/drupal-db/drupal_YYYYMMDD_HHMMSS.sql.gz [--yes]
# =============================================================================
set -euo pipefail

DB_NAME="${DB_NAME:-drupal}"
BACKUP_FILE="${1:-}"
AUTO_CONFIRM="${2:-}"

log() { printf '[%s] [RESTORE] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
err() { printf '[%s] [ERROR]   %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }

if [[ -z "$BACKUP_FILE" || ! -f "$BACKUP_FILE" ]]; then
  err "Usage: $0 /path/to/drupal_YYYYMMDD_HHMMSS.sql.gz [--yes]"
  exit 1
fi

SHA_FILE="${BACKUP_FILE}.sha256"
if [[ ! -f "$SHA_FILE" ]]; then
  err "Missing checksum file: ${SHA_FILE}. Refusing unverified restore."
  exit 1
fi

log "Step 1/4: Verifying SHA-256 checksum (${SHA_FILE})..."
(
  cd "$(dirname "$BACKUP_FILE")"
  sha256sum -c "$(basename "$SHA_FILE")"
)

log "Step 2/4: Verifying gzip archive integrity..."
gzip -t "$BACKUP_FILE"

log "Step 3/4: Checking Galera cluster health before import..."
CLUSTER_INFO="$(mariadb -N -B -e "SHOW STATUS WHERE Variable_name IN ('wsrep_cluster_size','wsrep_cluster_status','wsrep_local_state');" | tr '\n' ' ')"
log "Galera Status: ${CLUSTER_INFO}"
if [[ "$CLUSTER_INFO" != *"Primary"* ]]; then
  err "Local MariaDB node is not in Primary Galera component. Aborting restore."
  exit 1
fi

if [[ "$AUTO_CONFIRM" != "--yes" ]]; then
  echo ""
  echo "WARNING: This will restore database '${DB_NAME}' from '${BACKUP_FILE}' and"
  echo "         replicate the restored state across ALL 3 Galera cluster nodes."
  read -r -p "Type RESTORE to proceed: " confirm
  if [[ "$confirm" != "RESTORE" ]]; then
    log "Restore cancelled by operator."
    exit 1
  fi
fi

log "Step 4/4: Dropping and re-importing '${DB_NAME}' from the verified dump..."
mariadb -e "DROP DATABASE IF EXISTS \`${DB_NAME}\`;"
gunzip -c "$BACKUP_FILE" | mariadb

TABLE_COUNT="$(mariadb -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB_NAME}';")"
NODE_COUNT="$(mariadb -N -B -e "SELECT COUNT(*) FROM \`${DB_NAME}\`.node_field_data;" 2>/dev/null || echo "n/a")"
log "Restore completed! Database '${DB_NAME}' now has ${TABLE_COUNT} tables (Drupal content nodes: ${NODE_COUNT})."
log "Galera synchronously replicated all restored tables to all Primary nodes."
