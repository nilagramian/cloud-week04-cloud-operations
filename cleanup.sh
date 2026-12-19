#!/bin/bash
# ============================================================================
# Week 4 Assignment - Cleanup: delete every billable resource deploy.sh made,
# including CloudWatch alarms, dashboard, log groups and the SNS topic.
# Run after instructor verification. Reads IDs from week4-ids.env.
# ============================================================================
set -uo pipefail

[ -f week4-ids.env ] || { echo "week4-ids.env not found - nothing to clean."; exit 1; }
# shellcheck disable=SC1091
source week4-ids.env
echo "Cleaning up in region: $REGION"

echo "== 1. CloudWatch alarms, dashboard, log groups, SNS topic =="
aws cloudwatch delete-alarms --region "$REGION" --alarm-names \
  week4-high-cpu-az1 week4-high-cpu-az2 \
  week4-status-check-az1 week4-status-check-az2 \
  week4-unhealthy-host || true
aws cloudwatch delete-dashboards --dashboard-names week4-ops \
  --region "$REGION" || true
for GROUP in /week4/nginx/access /week4/nginx/error /week4/system/messages; do
  aws logs delete-log-group --log-group-name "$GROUP" \
    --region "$REGION" || true
done
[ -n "${SNS_ARN:-}" ] && aws sns delete-topic --topic-arn "$SNS_ARN" \
  --region "$REGION" || true

echo "== 2. Delete ALB and target group =="
[ -n "${ALB_ARN:-}" ] && aws elbv2 delete-load-balancer \
  --load-balancer-arn "$ALB_ARN" --region "$REGION" || true
for i in $(seq 1 20); do
  aws elbv2 describe-load-balancers --load-balancer-arns "${ALB_ARN:-none}" \
    --region "$REGION" >/dev/null 2>&1 || break
  sleep 10
done
[ -n "${TG_ARN:-}" ] && aws elbv2 delete-target-group \
  --target-group-arn "$TG_ARN" --region "$REGION" || true

echo "== 3. Terminate EC2 instances =="
IDS="${EC2_1:-} ${EC2_2:-}"
# shellcheck disable=SC2086
aws ec2 terminate-instances --instance-ids $IDS --region "$REGION" >/dev/null || true
# shellcheck disable=SC2086
aws ec2 wait instance-terminated --instance-ids $IDS --region "$REGION" || true

echo "== 4. IAM role and instance profile =="
aws iam remove-role-from-instance-profile \
  --instance-profile-name week4-instance-profile \
  --role-name week4-instance-role || true
aws iam delete-instance-profile \
  --instance-profile-name week4-instance-profile || true
aws iam detach-role-policy --role-name week4-instance-role \
  --policy-arn arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy || true
aws iam detach-role-policy --role-name week4-instance-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore || true
aws iam delete-role --role-name week4-instance-role || true

echo "== 5. NAT Gateway and Elastic IP =="
[ -n "${NAT_ID:-}" ] && aws ec2 delete-nat-gateway \
  --nat-gateway-id "$NAT_ID" --region "$REGION" >/dev/null || true
[ -n "${NAT_ID:-}" ] && aws ec2 wait nat-gateway-deleted \
  --nat-gateway-ids "$NAT_ID" --region "$REGION" || true
[ -n "${EIP_ALLOC:-}" ] && aws ec2 release-address \
  --allocation-id "$EIP_ALLOC" --region "$REGION" || true

echo "== 6. Security groups =="
[ -n "${APP_SG:-}" ] && aws ec2 delete-security-group \
  --group-id "$APP_SG" --region "$REGION" || true
[ -n "${ALB_SG:-}" ] && aws ec2 delete-security-group \
  --group-id "$ALB_SG" --region "$REGION" || true

echo "== 7. Route tables, subnets, Internet Gateway, VPC =="
for RT in "${PUB_RT:-}" "${PRI_RT:-}"; do
  [ -z "$RT" ] && continue
  for ASSOC in $(aws ec2 describe-route-tables --route-table-ids "$RT" \
      --region "$REGION" \
      --query 'RouteTables[0].Associations[?Main==`false`].RouteTableAssociationId' \
      --output text 2>/dev/null); do
    aws ec2 disassociate-route-table --association-id "$ASSOC" \
      --region "$REGION" >/dev/null || true
  done
  aws ec2 delete-route-table --route-table-id "$RT" --region "$REGION" || true
done

for SUB in "${PUB1:-}" "${PUB2:-}" "${PRI1:-}" "${PRI2:-}"; do
  [ -n "$SUB" ] && aws ec2 delete-subnet --subnet-id "$SUB" \
    --region "$REGION" || true
done

[ -n "${IGW_ID:-}" ] && aws ec2 detach-internet-gateway \
  --internet-gateway-id "$IGW_ID" --vpc-id "${VPC_ID:-}" \
  --region "$REGION" || true
[ -n "${IGW_ID:-}" ] && aws ec2 delete-internet-gateway \
  --internet-gateway-id "$IGW_ID" --region "$REGION" || true
[ -n "${VPC_ID:-}" ] && aws ec2 delete-vpc --vpc-id "$VPC_ID" \
  --region "$REGION" || true

echo "Cleanup complete. Verify in the console that no ALB, NAT Gateway,"
echo "EC2 instances, alarms, log groups or Elastic IPs remain in $REGION."
