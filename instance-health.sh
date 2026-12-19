#!/bin/bash
# ============================================================================
# instance-health.sh - on-instance health check and self-heal (Week 4 lab)
# ----------------------------------------------------------------------------
# Checks the web service, local HTTP response, disk usage and memory usage.
# If the service is down it restarts it (unless --no-restart is given) and
# verifies the recovery. Designed to be run by an operator over Session
# Manager, by SSM Run Command, or from cron.
#
# Usage:  ./instance-health.sh [--no-restart]
# Exit codes: 0 = healthy, 1 = problem found, 2 = usage/environment error
# ============================================================================
set -uo pipefail

SERVICE="nginx"
HEALTH_URL="http://127.0.0.1/health"
DISK_WARN_PERCENT=80
MEM_WARN_PERCENT=90
RESTART=1

case "${1:-}" in
  "") ;;
  --no-restart) RESTART=0 ;;
  *) echo "Usage: $0 [--no-restart]" >&2; exit 2 ;;
esac

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
STATUS=0

# --- 1. Service state --------------------------------------------------------
if ! command -v systemctl >/dev/null 2>&1; then
  log "FAIL systemctl not found - cannot check service $SERVICE"
  STATUS=1
elif systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
  log "OK   service $SERVICE is active"
else
  log "FAIL service $SERVICE is NOT active"
  STATUS=1
  if [ "$RESTART" -eq 1 ]; then
    log "ACTION restarting $SERVICE ..."
    if systemctl restart "$SERVICE" 2>/dev/null \
       && systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
      log "OK   service $SERVICE recovered after restart"
    else
      log "FAIL service $SERVICE did not recover - check: journalctl -u $SERVICE"
    fi
  else
    log "INFO restart skipped (--no-restart)"
  fi
fi

# --- 2. Local HTTP health ----------------------------------------------------
if ! command -v curl >/dev/null 2>&1; then
  log "FAIL curl not found - cannot check $HEALTH_URL"
  STATUS=1
else
  HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
    "$HEALTH_URL" 2>/dev/null || true)
  [ -z "$HTTP_CODE" ] && HTTP_CODE="000"
  if [ "$HTTP_CODE" = "200" ]; then
    log "OK   HTTP $HEALTH_URL returned 200"
  else
    log "FAIL HTTP $HEALTH_URL returned $HTTP_CODE (expected 200)"
    STATUS=1
  fi
fi

# --- 3. Disk usage -----------------------------------------------------------
DISK_USED=$(df --output=pcent / 2>/dev/null | tail -1 | tr -dc '0-9')
if [ -z "${DISK_USED:-}" ]; then
  log "WARN could not read disk usage"
elif [ "$DISK_USED" -ge "$DISK_WARN_PERCENT" ]; then
  log "WARN disk usage ${DISK_USED}% (threshold ${DISK_WARN_PERCENT}%)"
  STATUS=1
else
  log "OK   disk usage ${DISK_USED}%"
fi

# --- 4. Memory usage ---------------------------------------------------------
MEM_USED=$(free 2>/dev/null | awk '/^Mem:/ {printf "%d", $3/$2*100}')
if [ -z "${MEM_USED:-}" ]; then
  log "WARN could not read memory usage"
elif [ "$MEM_USED" -ge "$MEM_WARN_PERCENT" ]; then
  log "WARN memory usage ${MEM_USED}% (threshold ${MEM_WARN_PERCENT}%)"
  STATUS=1
else
  log "OK   memory usage ${MEM_USED}%"
fi

# --- Summary -----------------------------------------------------------------
if [ "$STATUS" -eq 0 ]; then
  log "RESULT healthy"
else
  log "RESULT problems found (see FAIL/WARN lines above)"
fi
exit "$STATUS"
