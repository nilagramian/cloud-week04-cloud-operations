#!/bin/bash
# ============================================================================
# ops-check.sh - external operations check for the Week 4 environment
# ----------------------------------------------------------------------------
# Run from the operator's laptop. Checks the application through the ALB
# (HTTP status + response time, with retries). If the AWS CLI and working
# credentials are available it also checks target-group health and the
# state of the week4-* CloudWatch alarms; if not, those checks are skipped
# with a WARN instead of failing the whole run.
#
# Usage:  ./ops-check.sh <ALB_URL> [target-group-arn]
#         AWS_REGION=ap-south-1 ./ops-check.sh http://<ALB_DNS> <TG_ARN>
# Exit codes: 0 = all checks pass, 1 = a check failed, 2 = usage error
# ============================================================================
set -uo pipefail

URL="${1:-}"
TG_ARN="${2:-}"
REGION="${AWS_REGION:-ap-south-1}"

if [ -z "$URL" ]; then
  echo "Usage: $0 <ALB_URL> [target-group-arn]" >&2
  exit 2
fi
command -v curl >/dev/null 2>&1 || { echo "ERROR: curl is required" >&2; exit 2; }

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
PASS=0; WARN=0; FAIL=0

# --- 1. HTTP health through the ALB (3 attempts) -----------------------------
HTTP_OK=0
for attempt in 1 2 3; do
  RESULT=$(curl -s -o /dev/null -w '%{http_code} %{time_total}' \
    --max-time 10 "$URL" 2>/dev/null || true)
  [ -z "$RESULT" ] && RESULT="000 0"
  CODE=${RESULT%% *}
  TIME=${RESULT##* }
  if [ "$CODE" = "200" ]; then
    log "OK   HTTP $URL -> 200 in ${TIME}s (attempt $attempt)"
    HTTP_OK=1
    break
  fi
  log "WARN HTTP $URL -> $CODE (attempt $attempt/3)"
  sleep 2
done
if [ "$HTTP_OK" -eq 1 ]; then PASS=$((PASS + 1)); else
  log "FAIL application not reachable at $URL"
  FAIL=$((FAIL + 1))
fi

# --- 2. AWS-side checks (skipped gracefully without CLI/credentials) ---------
if ! command -v aws >/dev/null 2>&1; then
  log "WARN AWS CLI not found - skipping target/alarm checks"
  WARN=$((WARN + 1))
elif ! aws sts get-caller-identity --region "$REGION" >/dev/null 2>&1; then
  log "WARN AWS credentials not working - skipping target/alarm checks"
  WARN=$((WARN + 1))
else
  # 2a. Target health
  if [ -n "$TG_ARN" ]; then
    STATES=$(aws elbv2 describe-target-health --target-group-arn "$TG_ARN" \
      --region "$REGION" \
      --query 'TargetHealthDescriptions[].TargetHealth.State' \
      --output text 2>/dev/null || echo "")
    if [ -z "$STATES" ]; then
      log "WARN could not read target health"
      WARN=$((WARN + 1))
    elif echo "$STATES" | grep -qv "healthy"; then
      log "FAIL target states: $STATES"
      FAIL=$((FAIL + 1))
    else
      log "OK   all targets healthy: $STATES"
      PASS=$((PASS + 1))
    fi
  else
    log "WARN no target-group ARN given - skipping target health check"
    WARN=$((WARN + 1))
  fi

  # 2b. Alarm states
  ALARMS=$(aws cloudwatch describe-alarms --alarm-name-prefix "week4-" \
    --region "$REGION" \
    --query 'MetricAlarms[].{Name:AlarmName,State:StateValue}' \
    --output text 2>/dev/null || echo "")
  if [ -z "$ALARMS" ]; then
    log "WARN no week4-* alarms found (or could not read them)"
    WARN=$((WARN + 1))
  elif echo "$ALARMS" | grep -q "ALARM"; then
    log "FAIL one or more alarms in ALARM state:"
    echo "$ALARMS" | sed 's/^/       /'
    FAIL=$((FAIL + 1))
  else
    log "OK   all week4-* alarms in OK state:"
    echo "$ALARMS" | sed 's/^/       /'
    PASS=$((PASS + 1))
  fi
fi

# --- Summary -----------------------------------------------------------------
log "RESULT pass=$PASS warn=$WARN fail=$FAIL"
[ "$FAIL" -eq 0 ]
