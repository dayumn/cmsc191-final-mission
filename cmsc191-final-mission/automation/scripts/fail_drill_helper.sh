#!/usr/bin/env bash
# =============================================================================
# fail_drill_helper.sh — Controlled HA-Web, HA-DB & Disaster Recovery Drill Tool
# CMSC 191 Final Mission: Enterprise HA Drupal 11.4.14 Infrastructure
#
# Run from jlpena1-web1 (Ansible Control Node) during lab verification &
# evidence capture. Automates deterministic fault injection and clean recovery.
#
# Usage:
#   ./fail_drill_helper.sh status              # Snapshot VIP, Web, HAProxy, & Galera state
#   ./fail_drill_helper.sh web-httpd-fail      # Layer 2 drill: stop httpd on web1 -> VIP moves to web2
#   ./fail_drill_helper.sh web-httpd-recover   # Restore httpd on web1 (observe nopreempt behavior)
#   ./fail_drill_helper.sh web-app-fail        # Layer 3 drill: inject HTTP 500 on web1 -> VIP moves
#   ./fail_drill_helper.sh web-app-recover     # Remove HTTP 500 fault on web1
#   ./fail_drill_helper.sh web-switchback      # Planned graceful switchback of VIP from web2 -> web1
#   ./fail_drill_helper.sh db-primary-fail     # Stop mariadb on db1 -> HAProxy promotes db2 (<4s)
#   ./fail_drill_helper.sh db-primary-recover  # Restart mariadb on db1 -> IST rejoin (wsrep_cluster_size=3)
#   ./fail_drill_helper.sh dr-simulate-drop    # Create fresh backup, DROP test table, prove replication, restore
# =============================================================================
set -euo pipefail

VIP="10.0.9.248"
WEB1_IP="192.168.10.11"
WEB2_IP="192.168.10.12"
DB1_IP="192.168.10.21"
DB2_IP="192.168.10.22"
DB3_IP="192.168.10.23"
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=4 -o StrictHostKeyChecking=no"

hdr() { printf '\n=== %s ===\n' "$*"; }

cmd_status() {
  hdr "1. VIP Ownership (Target VIP: ${VIP})"
  for h in "jlpena1-web1:${WEB1_IP}" "jlpena1-web2:${WEB2_IP}"; do
    local name="${h%%:*}" ip="${h##*:}"
    local role
    role="$(ssh $SSH_OPTS root@"$ip" "ip -4 addr show dev enp0s3 | grep -q '${VIP}/' && echo 'MASTER (HOLDS VIP)' || echo 'BACKUP'" 2>/dev/null || echo 'UNREACHABLE')"
    printf "  %-14s (%s): %s\n" "$name" "$ip" "$role"
  done

  hdr "2. Live VIP HTTP Probe (http://${VIP}/user/login)"
  curl -sS -D - -o /dev/null --max-time 3 "http://${VIP}/user/login" | grep -E "HTTP/|X-HA-Web-Node" || echo "  VIP HTTP UNREACHABLE"

  hdr "3. Galera 3-Node Quorum & HTTP :9200 Health Probes"
  for h in "jlpena1-db1:${DB1_IP}" "jlpena1-db2:${DB2_IP}" "jlpena1-db3:${DB3_IP}"; do
    local name="${h%%:*}" ip="${h##*:}"
    local probe
    probe="$(curl -sS --max-time 2 -w ' [HTTP %{http_code}]' "http://${ip}:9200/" 2>/dev/null || echo 'UNREACHABLE [HTTP 000]')"
    printf "  %-14s (%s): %s\n" "$name" "$ip" "$(echo "$probe" | tr '\n' ' ')"
  done

  hdr "4. Local HAProxy Backends (web1 127.0.0.1:8404)"
  curl -sS "http://127.0.0.1:8404/stats;csv" 2>/dev/null | awk -F, '/^galera_cluster,jlpena1-db/{printf "  %-14s status=%-6s role=%s\n", $2, $18, ($20==1?"BACKUP":"PRIMARY")}' || true
}

cmd_web_httpd_fail() {
  hdr "DRILL: Layer 2 Web Service Failure (systemctl stop httpd on web1)"
  systemctl stop httpd
  echo "Stopped httpd on web1. Waiting 6s for Keepalived check_drupal.sh (fall=2 x 2s)..."
  sleep 6
  cmd_status
}

cmd_web_httpd_recover() {
  hdr "RECOVERY: Starting httpd on web1 (observing nopreempt policy)"
  systemctl start httpd
  sleep 5
  cmd_status
}

cmd_web_app_fail() {
  hdr "DRILL: Layer 3 Application Fault (httpd UP, Drupal returns HTTP 500 on web1)"
  if [[ ! -f /var/www/drupal/index.php.drillbak ]]; then
    cp -a /var/www/drupal/index.php /var/www/drupal/index.php.drillbak
  fi
  printf '<?php http_response_code(500); echo "Simulated Drupal Bootstrap Fatal Error"; ?>\n' > /var/www/drupal/index.php
  echo "Injected HTTP 500 in web1 index.php while httpd stays RUNNING. Waiting 9s..."
  sleep 9
  cmd_status
}

cmd_web_app_recover() {
  hdr "RECOVERY: Restoring web1 index.php"
  if [[ -f /var/www/drupal/index.php.drillbak ]]; then
    mv -f /var/www/drupal/index.php.drillbak /var/www/drupal/index.php
    chown apache:apache /var/www/drupal/index.php
    restorecon -v /var/www/drupal/index.php >/dev/null 2>&1 || true
  fi
  sleep 5
  cmd_status
}

cmd_web_switchback() {
  hdr "PLANNED SWITCHBACK: Reloading Keepalived on web2 to return VIP to web1"
  ssh $SSH_OPTS root@"${WEB2_IP}" "systemctl restart keepalived"
  sleep 4
  cmd_status
}

cmd_db_primary_fail() {
  hdr "DRILL: Stopping MariaDB on primary Galera node db1 (${DB1_IP})"
  ssh $SSH_OPTS root@"${DB1_IP}" "systemctl stop mariadb"
  echo "Stopped mariadb on db1. Waiting 5s for HAProxy HTTP :9200 failover to db2..."
  sleep 5
  cmd_status
}

cmd_db_primary_recover() {
  hdr "RECOVERY: Starting MariaDB on db1 (automatic IST rejoin)"
  ssh $SSH_OPTS root@"${DB1_IP}" "systemctl start mariadb"
  echo "Waiting 8s for db1 to complete Galera IST rejoin to Synced (state=4)..."
  sleep 8
  cmd_status
}

cmd_dr_simulate_drop() {
  hdr "DRILL: Logical Corruption (Replicated DROP TABLE) & Off-Node Backup Restore"
  echo "1. Creating fresh verified backup on db3..."
  ssh $SSH_OPTS root@"${DB3_IP}" "/usr/local/bin/backup_drupal_db.sh"
  local latest
  latest="$(ssh $SSH_OPTS root@"${DB3_IP}" "ls -1t /var/backups/drupal-db/drupal_*.sql.gz | head -n 1")"
  echo "   Backup created: ${latest}"

  echo "2. Simulating catastrophic human error: DROP TABLE drupal.node_field_data on db1..."
  ssh $SSH_OPTS root@"${DB1_IP}" "mariadb drupal -e 'DROP TABLE node_field_data;'"
  echo "   Proving error replicated synchronously to db2 & db3:"
  for ip in "$DB1_IP" "$DB2_IP" "$DB3_IP"; do
    printf "   %s -> " "$ip"
    ssh $SSH_OPTS root@"$ip" "mariadb drupal -N -B -e \"SHOW TABLES LIKE 'node_field_data';\" | wc -l | awk '{print \"node_field_data exists=\" \$1}'"
  done

  echo "3. Restoring from verified backup via restore_drupal_db.sh on db3..."
  ssh $SSH_OPTS root@"${DB3_IP}" "/usr/local/bin/restore_drupal_db.sh '${latest}' --yes"

  echo "4. Confirming restored table synchronously propagated back to db1, db2, and db3:"
  for ip in "$DB1_IP" "$DB2_IP" "$DB3_IP"; do
    printf "   %s -> " "$ip"
    ssh $SSH_OPTS root@"$ip" "mariadb drupal -N -B -e 'SELECT COUNT(*) FROM node_field_data;' | awk '{print \"node_field_data rows=\" \$1}'"
  done
  cmd_status
}

case "${1:-status}" in
  status)             cmd_status ;;
  web-httpd-fail)     cmd_web_httpd_fail ;;
  web-httpd-recover)  cmd_web_httpd_recover ;;
  web-app-fail)       cmd_web_app_fail ;;
  web-app-recover)    cmd_web_app_recover ;;
  web-switchback)     cmd_web_switchback ;;
  db-primary-fail)    cmd_db_primary_fail ;;
  db-primary-recover) cmd_db_primary_recover ;;
  dr-simulate-drop)   cmd_dr_simulate_drop ;;
  *)
    sed -n '10,20p' "$0"
    exit 1
    ;;
esac
