# Week 4 — Cloud Monitoring, Automation and Security Operations (AWS)

**Course:** Cloud Computing (AWS) · IT-SIMPLERA SOLUTIONS
**Student:** Shahid Ullah · ITSCC-B02-1081

Operate the AWS environment from previous weeks like a cloud operations
engineer: CloudWatch metrics, alarms and dashboard; log collection with
retention; Session Manager access; Bash operations scripts; a controlled
fault simulation diagnosed from telemetry; a security review; and an
operations runbook ([RUNBOOK.md](RUNBOOK.md)).

## Objective

- Inventory the environment with cost drivers.
- Inspect EC2 metrics (CPU, network, status checks) in CloudWatch.
- Alarm on sustained high CPU (plus unhealthy-host and status-check
  alarms), notifying an SNS topic.
- Collect Nginx and system logs with the CloudWatch agent, 7-day retention.
- Use Session Manager instead of SSH.
- Bash scripts: `ops-check.sh` (external checks) and `instance-health.sh`
  (on-instance check + self-heal), both with error handling and exit codes.
- Simulate a fault, diagnose from metrics/logs/target health, restore,
  and write the incident report.
- Security review and runbook.

## Architecture

```
                        Internet
                            |
                     HTTP :80
                            |
              +-------------------------------+
              |  Application Load Balancer    |
              +---------------+---------------+
                       /               \
              +---------------+   +---------------+
              | EC2 app AZ-a  |   | EC2 app AZ-b  |
              | Nginx + CW    |   | Nginx + CW    |
              | agent, private|   | agent, private|
              +-------+-------+   +-------+-------+
                      |                   |
        metrics/logs  v                   v
              +-----------------------------------+
              | Amazon CloudWatch                 |
              | dashboard week4-ops, 5 alarms,    |
              | log groups /week4/* (7-day        |
              | retention) -> SNS week4-alerts    |
              +-----------------------------------+

   Operator --(Session Manager / Run Command)--> EC2 (no SSH, no public IP)
   Operator --(ops-check.sh)--> ALB URL + target health + alarm states
```

## Prerequisites

- AWS account with permission for VPC, EC2, ELBv2, IAM, CloudWatch, SNS,
  Logs and SSM. AWS CLI v2 configured (`aws configure`).
- Budget approval: ALB, NAT Gateway, EC2, detailed monitoring, alarms and
  log storage cost money while running. Run `cleanup.sh` after assessment.
- Instructor approval before the fault simulation (test environment only).

## Deployment

```bash
chmod +x deploy.sh cleanup.sh ops-check.sh instance-health.sh
./deploy.sh
# optional email alerts (confirm the subscription from your inbox):
ALERT_EMAIL=you@example.com ./deploy.sh
```

`deploy.sh` builds the network, security groups, IAM role (CloudWatch
agent + Session Manager policies), log groups with 7-day retention, SNS
topic, two instances with detailed monitoring and the CloudWatch agent,
the ALB, five alarms and the `week4-ops` dashboard, then prints the
application URL and test commands. Default region `ap-south-1`.

## Validation

```bash
# External operations check (HTTP + target health + alarm states)
./ops-check.sh http://<ALB_DNS> <TARGET_GROUP_ARN>

# On an instance (Session Manager session or Run Command):
/usr/local/bin/instance-health.sh

# Alarm states
aws cloudwatch describe-alarms --alarm-name-prefix week4- \
  --query 'MetricAlarms[].{Name:AlarmName,State:StateValue}' --output table

# Recent Nginx errors from CloudWatch Logs
aws logs filter-log-events --log-group-name /week4/nginx/error \
  --start-time $(($(date +%s) - 3600))000 --limit 20
```

### Controlled fault simulation

```bash
# 1. Inject fault: stop Nginx on instance 1
aws ssm send-command --instance-ids <EC2_1> \
  --document-name AWS-RunShellScript \
  --parameters 'commands=["systemctl stop nginx"]'

# 2. Observe: target turns unhealthy, week4-unhealthy-host alarm fires,
#    ALB keeps serving from instance 2, ops-check.sh reports the failure.

# 3. Diagnose: target health, dashboard, /week4/nginx/error logs,
#    instance-health.sh via Run Command shows nginx inactive.

# 4. Restore
aws ssm send-command --instance-ids <EC2_1> \
  --document-name AWS-RunShellScript \
  --parameters 'commands=["systemctl start nginx"]'
```

### High-CPU alarm test

Run CPU load on one instance for ~5 minutes via Run Command
(`timeout 300 bash -c 'while :; do :; done'` twice in background), watch
`week4-high-cpu-az1` enter ALARM, then let it return to OK. Small,
time-boxed load on your own test instance only — no load testing shared
systems.

## Cleanup

```bash
./cleanup.sh
```

Deletes alarms, dashboard, log groups, SNS topic, ALB, target group,
instances, IAM role/profile, NAT Gateway, Elastic IP, security groups,
subnets and VPC. Verify nothing billable remains.

## Security notes

- No SSH ingress and no public IPs on instances; Session Manager only.
- App security group accepts HTTP only from the ALB security group.
- Instance role carries only CloudWatchAgentServerPolicy and
  AmazonSSMManagedInstanceCore.
- Log retention is 7 days to bound storage cost; no secrets in logs or Git.
