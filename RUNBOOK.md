# Operations Runbook — Week 4 Environment

**Owner:** Shahid Ullah · ITSCC-B02-1081 · **Region:** ap-south-1
**Environment:** ALB + 2 EC2 app instances (private subnets, two AZs),
CloudWatch dashboard `week4-ops`, alarms `week4-*`, log groups `/week4/*`,
SNS topic `week4-alerts`. Administration via Session Manager only.

## 1. Routine checks

| When | Check | How | Healthy result |
|---|---|---|---|
| Start of day | Application reachable | `./ops-check.sh http://<ALB_DNS> <TG_ARN>` | `fail=0`, both targets healthy |
| Start of day | Alarms | CloudWatch → Alarms, filter `week4-` | All `OK` |
| Daily | Dashboard | CloudWatch → Dashboards → `week4-ops` | CPU < 70%, unhealthy hosts = 0 |
| Daily | Error logs | Logs → `/week4/nginx/error`, last 24 h | No repeating errors |
| Weekly | Disk/memory trend | Dashboard memory widget; `instance-health.sh` via Run Command | Disk < 80%, memory < 90% |
| Weekly | Cost | Billing → Cost Explorer, group by service | No unexpected service growing |

## 2. Alarm response

### week4-high-cpu-az1 / az2 (CPU > 70% for 3 minutes)
1. Open the dashboard; confirm which instance and whether load is real
   (request count rising too?) or a runaway process.
2. Session Manager into the instance; `top` to find the process.
3. If it is the application under genuine load: note the time, check the
   other instance is healthy, and consider a larger instance or Auto
   Scaling (instructor approval in lab).
4. If it is a stuck/looping process: restart the service
   (`systemctl restart nginx`), watch CPU fall and the alarm return to OK.
5. Record start/end time and cause in the incident log.

### week4-unhealthy-host (a target failed health checks)
1. EC2 → Target Groups → `week4-app-tg`: which target, since when?
2. Run `./ops-check.sh` — the site should still answer from the healthy
   instance. If both targets are unhealthy, treat as site-down (below).
3. On the affected instance (Session Manager or Run Command):
   `/usr/local/bin/instance-health.sh` — it reports and restarts Nginx.
4. Check `/week4/nginx/error` logs around the failure time.
5. Confirm target returns to `healthy` and alarm returns to `OK`.

### week4-status-check-az1 / az2 (instance status check failed)
1. EC2 console: instance state and status checks; note any AWS event.
2. Try Session Manager; if unreachable, reboot the instance from the
   console (instance store data is lost; this app is stateless).
3. If reboot does not recover it, terminate and relaunch from
   `deploy.sh` user data, re-register with the target group.
4. The ALB serves from the other AZ meanwhile — verify with ops-check.

### Site down (ALB not answering / both targets unhealthy)
1. `./ops-check.sh` output: HTTP code and target states.
2. ALB listener and target group in console; security groups unchanged?
3. Both instances via Session Manager: `instance-health.sh` on each.
4. CloudWatch Logs `/week4/nginx/error` and `/week4/system/messages`.
5. Restore one instance first, confirm traffic, then the second.
6. If the cause is outside the instances (AWS event, DNS), escalate.

## 3. Incident procedure

1. **Detect** — alarm, dashboard, or ops-check failure. Note the time.
2. **Assess** — user impact: full outage, degraded (one AZ), or no impact.
3. **Investigate with evidence** — target health, metrics, logs; do not
   guess or restart blindly before capturing symptoms.
4. **Act** — smallest corrective action first (restart service → reboot
   instance → relaunch).
5. **Verify** — ops-check `fail=0`, targets healthy, alarms back to OK.
6. **Record** — timeline, symptoms, evidence, root cause, corrective
   action, follow-ups. Template in the lab report, Section 10.

## 4. Escalation

- Lab environment: escalate to the instructor if the fault is not
  understood within 30 minutes, if both AZs are affected, or before any
  change to security groups/IAM.
- Never open SSH or public access as a shortcut during an incident.
- Never delete logs or alarms to "clear" an incident.

## 5. Access

- Session Manager: EC2 → instance → Connect → Session Manager, or
  `aws ssm start-session --target <instance-id>`.
- Run Command for scripted actions:
  `aws ssm send-command --instance-ids <id> --document-name AWS-RunShellScript --parameters 'commands=["/usr/local/bin/instance-health.sh"]'`
- Requirements: SSM agent (preinstalled on Amazon Linux 2023), instance
  role with AmazonSSMManagedInstanceCore, outbound HTTPS (443) via NAT.

## 6. Cleanup (end of lab / after assessment)

1. Export evidence first (screenshots, alarm history, incident report).
2. Run `./cleanup.sh`.
3. Verify in console: no ALB, NAT Gateway, EC2, alarms, dashboard, log
   groups, SNS topic or Elastic IPs remain in ap-south-1.
4. Check Billing the next day to confirm charges stopped.
