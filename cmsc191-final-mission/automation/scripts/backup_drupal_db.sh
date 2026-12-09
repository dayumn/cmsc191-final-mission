#!/usr/bin/env bash
# =============================================================================
# backup_drupal_db.sh — Parameterized Logical Backup + SHA-256 + Off-Node Sync
# CMSC 191 Final Mission: Enterprise HA Drupal 11.4.14 Infrastructure
#
# Runs on non-primary Galera node (jlpena1-db3) via drupal-db-backup.timer or
# on-demand. Produces a transactionally consistent gzipped SQL dump independent
# of Galera replication, writes a SHA-256 digest, enforces 7-day retention, and
# copies the verified archive off-node to jlpena1-web1:/var/backups/drupal-db/.
#
# Environment Variables (all parameterized):
#   DB_NAME         (default: drupal)
#   DB_DEFAULTS_CNF (default: /root/.my.cnf.backup)
#   BACKUP_DIR      (default: /var/backups/drupal-db)
#   RETENTION_DAYS  (default: 7)
#   OFFNODE_HOST    (default: 192.168.10.11)
#   OFFNODE_USER    (default: root)
#   OFFNODE_DIR     (default: /var/backups/drupal-db)
# =============================================================================
set -euo pipefail

DB_NAME="${DB_NAME:-drupal}"
DB_DEFAULTS_CNF="${DB_DEFAULTS_CNF:-/root/.my.cnf.backup}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/drupal-db}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
OFFNODE_HOST="${OFFNODE_HOST:-192.168.10.11}"
OFFNODE_USER="${OFFNODE_USER:-root}"
OFFNODE_DIR="${OFFNODE_DIR:-/var/backups/drupal-db}"

TIMESTAMP="$(date '+%Y%m%d_%H%M%S')"
DUMP_FILE="${BACKUP_DIR}/${DB_NAME}_${TIMESTAMP}.sql.gz"
SHA_FILE="${DUMP_FILE}.sha256"

log() { printf '[%s] [BACKUP] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
err() { printf '[%s] [ERROR]  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }

main() {
  mkdir -p "$BACKUP_DIR"
  chmod 0700 "$BACKUP_DIR"

  # 1. Verify local Galera node is Synced (state=4) before dumping
  local state
  state="$(mariadb --defaults-extra-file="$DB_DEFAULTS_CNF" -N -B -e "SHOW STATUS LIKE 'wsrep_local_state';" | awk '{print $2}' || true)"
  if [[ "$state" != "4" ]]; then
    err "Refusing backup: local Galera wsrep_local_state='${state:-unknown}' (expected 4 = Synced)."
    exit 1
  fi

  # 2. Consistent non-blocking InnoDB snapshot dump + gzip compression
  log "Starting mariadb-dump of database '${DB_NAME}' -> ${DUMP_FILE}"
  mariadb-dump \
    --defaults-extra-file="$DB_DEFAULTS_CNF" \
    --single-transaction \
    --quick \
    --routines \
    --triggers \
    --events \
    --databases "$DB_NAME" \
    | gzip -9 > "$DUMP_FILE"

  # Verify gzip stream integrity before computing checksum
  if ! gzip -t "$DUMP_FILE"; then
    err "Gzip integrity check failed for ${DUMP_FILE}!"
    rm -f "$DUMP_FILE"
    exit 1
  fi

  chmod 0600 "$DUMP_FILE"

  # 3. Generate SHA-256 checksum (relative filename for portable verification)
  (
    cd "$BACKUP_DIR"
    sha256sum "$(basename "$DUMP_FILE")" > "$(basename "$SHA_FILE")"
  )
  chmod 0600 "$SHA_FILE"
  log "Generated SHA-256 digest: $(cat "$SHA_FILE")"

  # 4. Enforce local retention policy (default: 7 days)
  log "Pruning local backups older than ${RETENTION_DAYS} days..."
  find "$BACKUP_DIR" -maxdepth 1 -type f \( -name "${DB_NAME}_*.sql.gz" -o -name "${DB_NAME}_*.sql.gz.sha256" \) -mtime +"$RETENTION_DAYS" -delete

  # 5. Transfer dump + checksum off-node to web1 over private network (enp0s8)
  #    Retried so a transient network blip does not discard a valid local backup.
  if [[ -n "$OFFNODE_HOST" ]]; then
    local attempt archived=0
    for attempt in 1 2 3; do
      if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
           "${OFFNODE_USER}@${OFFNODE_HOST}" "mkdir -p '${OFFNODE_DIR}' && chmod 0700 '${OFFNODE_DIR}'" \
         && scp -q -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
              "$DUMP_FILE" "$SHA_FILE" "${OFFNODE_USER}@${OFFNODE_HOST}:${OFFNODE_DIR}/" \
         && ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
              "${OFFNODE_USER}@${OFFNODE_HOST}" \
              "cd '${OFFNODE_DIR}' && sha256sum -c '$(basename "$SHA_FILE")' && find '${OFFNODE_DIR}' -maxdepth 1 -type f \( -name '${DB_NAME}_*.sql.gz' -o -name '${DB_NAME}_*.sql.gz.sha256' \) -mtime +${RETENTION_DAYS} -delete"; then
        archived=1
        break
      fi
      log "Off-node archive attempt ${attempt}/3 failed; retrying in 5s..."
      sleep 5
    done
    if (( archived == 1 )); then
      log "Off-node archive checksum verified on ${OFFNODE_HOST}."
    else
      err "Off-node archive FAILED after 3 attempts. Local backup is intact: ${DUMP_FILE}"
      : > "${BACKUP_DIR}/.archive-pending"
    fi
  fi

  log "Backup complete: $(du -h "$DUMP_FILE" | awk '{print $1}') saved."
}

main
