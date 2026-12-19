#!/bin/bash
# Week 4 - EC2 user data: Nginx application + CloudWatch agent (Nginx/system
# logs, memory and disk metrics) + instance-health.sh operations script.
set -e

dnf install -y nginx amazon-cloudwatch-agent

# --- Application page with distinct backend identifier (IMDSv2) --------------
TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/instance-id)
AZ=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" \
  http://169.254.169.254/latest/meta-data/placement/availability-zone)

cat > /usr/share/nginx/html/index.html <<EOF
<!DOCTYPE html>
<html>
<head><title>Week 4 - Cloud Operations</title></head>
<body style="font-family: Arial, sans-serif; text-align: center; margin-top: 80px;">
  <h1>Week 4: Monitored Web Application</h1>
  <p>Backend identifier: <b>$INSTANCE_ID</b></p>
  <p>Availability Zone: <b>$AZ</b></p>
  <p>Metrics, logs and alarms: Amazon CloudWatch</p>
</body>
</html>
EOF
echo "OK" > /usr/share/nginx/html/health

# --- Operations script (also in the GitHub repo as instance-health.sh) -------
cat > /usr/local/bin/instance-health.sh <<'HEALTHEOF'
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
HEALTHEOF
chmod +x /usr/local/bin/instance-health.sh

# --- CloudWatch agent: logs + memory/disk metrics ----------------------------
cat > /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json <<'EOF'
{
  "agent": {
    "metrics_collection_interval": 60,
    "run_as_user": "root"
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          {
            "file_path": "/var/log/nginx/access.log",
            "log_group_name": "/week4/nginx/access",
            "log_stream_name": "{instance_id}",
            "retention_in_days": 7
          },
          {
            "file_path": "/var/log/nginx/error.log",
            "log_group_name": "/week4/nginx/error",
            "log_stream_name": "{instance_id}",
            "retention_in_days": 7
          },
          {
            "file_path": "/var/log/messages",
            "log_group_name": "/week4/system/messages",
            "log_stream_name": "{instance_id}",
            "retention_in_days": 7
          }
        ]
      }
    }
  },
  "metrics": {
    "namespace": "Week4/App",
    "append_dimensions": {
      "InstanceId": "${aws:InstanceId}"
    },
    "metrics_collected": {
      "mem": {
        "measurement": ["mem_used_percent"],
        "metrics_collection_interval": 60
      },
      "disk": {
        "measurement": ["disk_used_percent"],
        "resources": ["/"],
        "metrics_collection_interval": 60
      }
    }
  }
}
EOF

/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json

systemctl enable nginx amazon-cloudwatch-agent
systemctl start nginx
