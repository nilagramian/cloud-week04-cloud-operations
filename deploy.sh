#!/bin/bash
# ============================================================================
# Week 4 Assignment - Cloud Monitoring, Automation and Security Operations
# ----------------------------------------------------------------------------
# Deploys the monitored environment: two EC2 instances (private subnets,
# behind an ALB, detailed monitoring on), CloudWatch agent log collection
# with 7-day retention, an SNS alert topic, five CloudWatch alarms
# (high CPU x2, unhealthy host, status check x2) and an operations
# dashboard. Session Manager is the administration path (no SSH rule).
#
# Usage:  chmod +x deploy.sh && ./deploy.sh
#         ALERT_EMAIL=you@example.com ./deploy.sh   # optional email alerts
# Before running: aws configure  (your own account credentials)
# Resource IDs are saved to week4-ids.env for cleanup.sh. ALB + NAT + EC2 +
# detailed monitoring + alarms + logs cost money while running: run
# cleanup.sh as soon as the assessment is done.
# ============================================================================
set -euo pipefail

REGION="ap-south-1"          # Mumbai - change if your course uses another region
AZ1="ap-south-1a"
AZ2="ap-south-1b"
INSTANCE_TYPE="t3.micro"
IDS_FILE="week4-ids.env"

command -v aws >/dev/null || { echo "AWS CLI not found. Install it first."; exit 1; }
aws sts get-caller-identity --region "$REGION" >/dev/null \
  || { echo "AWS credentials not working. Run: aws configure"; exit 1; }
[ -f user-data.sh ] || { echo "user-data.sh must be in the same folder."; exit 1; }

save() { echo "$1=$2" >> "$IDS_FILE"; }
: > "$IDS_FILE"
save REGION "$REGION"

echo "== 1. VPC and Internet Gateway =="
VPC_ID=$(aws ec2 create-vpc --cidr-block 10.0.0.0/16 --region "$REGION" \
  --query 'Vpc.VpcId' --output text)
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames --region "$REGION"
aws ec2 create-tags --resources "$VPC_ID" --region "$REGION" \
  --tags Key=Name,Value=week4-vpc
save VPC_ID "$VPC_ID"

IGW_ID=$(aws ec2 create-internet-gateway --region "$REGION" \
  --query 'InternetGateway.InternetGatewayId' --output text)
aws ec2 attach-internet-gateway --internet-gateway-id "$IGW_ID" \
  --vpc-id "$VPC_ID" --region "$REGION"
save IGW_ID "$IGW_ID"

echo "== 2. Subnets: public (ALB) and private (EC2) in two AZs =="
PUB1=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.1.0/24 \
  --availability-zone "$AZ1" --region "$REGION" --query 'Subnet.SubnetId' --output text)
PUB2=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.2.0/24 \
  --availability-zone "$AZ2" --region "$REGION" --query 'Subnet.SubnetId' --output text)
PRI1=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.11.0/24 \
  --availability-zone "$AZ1" --region "$REGION" --query 'Subnet.SubnetId' --output text)
PRI2=$(aws ec2 create-subnet --vpc-id "$VPC_ID" --cidr-block 10.0.12.0/24 \
  --availability-zone "$AZ2" --region "$REGION" --query 'Subnet.SubnetId' --output text)
aws ec2 modify-subnet-attribute --subnet-id "$PUB1" --map-public-ip-on-launch --region "$REGION"
aws ec2 modify-subnet-attribute --subnet-id "$PUB2" --map-public-ip-on-launch --region "$REGION"
aws ec2 create-tags --resources "$PUB1" --region "$REGION" --tags Key=Name,Value=week4-public-az1
aws ec2 create-tags --resources "$PUB2" --region "$REGION" --tags Key=Name,Value=week4-public-az2
aws ec2 create-tags --resources "$PRI1" --region "$REGION" --tags Key=Name,Value=week4-private-az1
aws ec2 create-tags --resources "$PRI2" --region "$REGION" --tags Key=Name,Value=week4-private-az2
save PUB1 "$PUB1"; save PUB2 "$PUB2"; save PRI1 "$PRI1"; save PRI2 "$PRI2"

echo "== 3. NAT Gateway (private subnets need outbound: updates, CW, SSM) =="
EIP_ALLOC=$(aws ec2 allocate-address --domain vpc --region "$REGION" \
  --query 'AllocationId' --output text)
save EIP_ALLOC "$EIP_ALLOC"
NAT_ID=$(aws ec2 create-nat-gateway --subnet-id "$PUB1" \
  --allocation-id "$EIP_ALLOC" --region "$REGION" \
  --query 'NatGateway.NatGatewayId' --output text)
save NAT_ID "$NAT_ID"
aws ec2 wait nat-gateway-available --nat-gateway-ids "$NAT_ID" --region "$REGION"

echo "== 4. Route tables =="
PUB_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" --region "$REGION" \
  --query 'RouteTable.RouteTableId' --output text)
aws ec2 create-route --route-table-id "$PUB_RT" --destination-cidr-block 0.0.0.0/0 \
  --gateway-id "$IGW_ID" --region "$REGION" >/dev/null
aws ec2 associate-route-table --route-table-id "$PUB_RT" --subnet-id "$PUB1" --region "$REGION" >/dev/null
aws ec2 associate-route-table --route-table-id "$PUB_RT" --subnet-id "$PUB2" --region "$REGION" >/dev/null
save PUB_RT "$PUB_RT"

PRI_RT=$(aws ec2 create-route-table --vpc-id "$VPC_ID" --region "$REGION" \
  --query 'RouteTable.RouteTableId' --output text)
aws ec2 create-route --route-table-id "$PRI_RT" --destination-cidr-block 0.0.0.0/0 \
  --nat-gateway-id "$NAT_ID" --region "$REGION" >/dev/null
aws ec2 associate-route-table --route-table-id "$PRI_RT" --subnet-id "$PRI1" --region "$REGION" >/dev/null
aws ec2 associate-route-table --route-table-id "$PRI_RT" --subnet-id "$PRI2" --region "$REGION" >/dev/null
save PRI_RT "$PRI_RT"

echo "== 5. Security groups (least privilege) =="
ALB_SG=$(aws ec2 create-security-group --group-name week4-alb-sg \
  --description "ALB - HTTP from internet" --vpc-id "$VPC_ID" \
  --region "$REGION" --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress --group-id "$ALB_SG" \
  --protocol tcp --port 80 --cidr 0.0.0.0/0 --region "$REGION"
save ALB_SG "$ALB_SG"

APP_SG=$(aws ec2 create-security-group --group-name week4-app-sg \
  --description "App - HTTP only from ALB" --vpc-id "$VPC_ID" \
  --region "$REGION" --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress --group-id "$APP_SG" \
  --protocol tcp --port 80 --source-group "$ALB_SG" --region "$REGION"
save APP_SG "$APP_SG"

echo "== 6. IAM role: CloudWatch agent + Session Manager =="
aws iam create-role --role-name week4-instance-role \
  --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}' \
  >/dev/null 2>&1 || true
aws iam attach-role-policy --role-name week4-instance-role \
  --policy-arn arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy || true
aws iam attach-role-policy --role-name week4-instance-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore || true
aws iam create-instance-profile --instance-profile-name week4-instance-profile \
  >/dev/null 2>&1 || true
aws iam add-role-to-instance-profile \
  --instance-profile-name week4-instance-profile \
  --role-name week4-instance-role 2>/dev/null || true
sleep 10   # IAM propagation

echo "== 7. CloudWatch log groups with 7-day retention =="
for GROUP in /week4/nginx/access /week4/nginx/error /week4/system/messages; do
  aws logs create-log-group --log-group-name "$GROUP" \
    --region "$REGION" 2>/dev/null || true
  aws logs put-retention-policy --log-group-name "$GROUP" \
    --retention-in-days 7 --region "$REGION"
done

echo "== 8. SNS alert topic =="
SNS_ARN=$(aws sns create-topic --name week4-alerts --region "$REGION" \
  --query 'TopicArn' --output text)
save SNS_ARN "$SNS_ARN"
if [ -n "${ALERT_EMAIL:-}" ]; then
  aws sns subscribe --topic-arn "$SNS_ARN" --protocol email \
    --notification-endpoint "$ALERT_EMAIL" --region "$REGION" >/dev/null
  echo "Email subscription created for $ALERT_EMAIL - confirm it from your inbox."
else
  echo "No ALERT_EMAIL set - topic created without subscription."
  echo "Subscribe later: aws sns subscribe --topic-arn $SNS_ARN --protocol email --notification-endpoint you@example.com"
fi

echo "== 9. Two EC2 instances, detailed monitoring (1-minute metrics) =="
AMI_ID=$(aws ssm get-parameter \
  --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
  --region "$REGION" --query 'Parameter.Value' --output text)

EC2_1=$(aws ec2 run-instances --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" \
  --subnet-id "$PRI1" --security-group-ids "$APP_SG" \
  --iam-instance-profile Name=week4-instance-profile \
  --monitoring Enabled=true \
  --user-data file://user-data.sh \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=week4-app-az1}]' \
  --region "$REGION" --query 'Instances[0].InstanceId' --output text)
save EC2_1 "$EC2_1"

EC2_2=$(aws ec2 run-instances --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" \
  --subnet-id "$PRI2" --security-group-ids "$APP_SG" \
  --iam-instance-profile Name=week4-instance-profile \
  --monitoring Enabled=true \
  --user-data file://user-data.sh \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=week4-app-az2}]' \
  --region "$REGION" --query 'Instances[0].InstanceId' --output text)
save EC2_2 "$EC2_2"

aws ec2 wait instance-running --instance-ids "$EC2_1" "$EC2_2" --region "$REGION"
echo "Instances running: $EC2_1 ($AZ1), $EC2_2 ($AZ2)"

echo "== 10. Application Load Balancer, target group, listener =="
ALB_ARN=$(aws elbv2 create-load-balancer --name week4-alb \
  --subnets "$PUB1" "$PUB2" --security-groups "$ALB_SG" \
  --scheme internet-facing --type application --ip-address-type ipv4 \
  --region "$REGION" --query 'LoadBalancers[0].LoadBalancerArn' --output text)
save ALB_ARN "$ALB_ARN"

TG_ARN=$(aws elbv2 create-target-group --name week4-app-tg \
  --protocol HTTP --port 80 --vpc-id "$VPC_ID" --target-type instance \
  --health-check-protocol HTTP --health-check-path /health \
  --health-check-interval-seconds 10 \
  --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
  --matcher HttpCode=200 \
  --region "$REGION" --query 'TargetGroups[0].TargetGroupArn' --output text)
save TG_ARN "$TG_ARN"

aws elbv2 register-targets --target-group-arn "$TG_ARN" \
  --targets Id="$EC2_1" Id="$EC2_2" --region "$REGION"

aws elbv2 create-listener --load-balancer-arn "$ALB_ARN" \
  --protocol HTTP --port 80 \
  --default-actions Type=forward,TargetGroupArn="$TG_ARN" \
  --region "$REGION" >/dev/null

aws elbv2 wait load-balancer-available --load-balancer-arns "$ALB_ARN" --region "$REGION"
ALB_DNS=$(aws elbv2 describe-load-balancers --load-balancer-arns "$ALB_ARN" \
  --region "$REGION" --query 'LoadBalancers[0].DNSName' --output text)
save ALB_DNS "$ALB_DNS"

echo "== 11. CloudWatch alarms -> SNS =="
# High CPU per instance: >70% average for 3 consecutive minutes
for PAIR in "az1 $EC2_1" "az2 $EC2_2"; do
  set -- $PAIR
  aws cloudwatch put-metric-alarm \
    --alarm-name "week4-high-cpu-$1" \
    --alarm-description "CPU above 70% for 3 minutes on week4-app-$1" \
    --namespace AWS/EC2 --metric-name CPUUtilization \
    --dimensions Name=InstanceId,Value="$2" \
    --statistic Average --period 60 \
    --evaluation-periods 3 --datapoints-to-alarm 3 \
    --threshold 70 --comparison-operator GreaterThanThreshold \
    --treat-missing-data notBreaching \
    --alarm-actions "$SNS_ARN" --ok-actions "$SNS_ARN" \
    --region "$REGION"
  # Instance status check failure
  aws cloudwatch put-metric-alarm \
    --alarm-name "week4-status-check-$1" \
    --alarm-description "Instance status check failed on week4-app-$1" \
    --namespace AWS/EC2 --metric-name StatusCheckFailed_Instance \
    --dimensions Name=InstanceId,Value="$2" \
    --statistic Maximum --period 60 \
    --evaluation-periods 2 --datapoints-to-alarm 2 \
    --threshold 1 --comparison-operator GreaterThanOrEqualToThreshold \
    --treat-missing-data notBreaching \
    --alarm-actions "$SNS_ARN" --ok-actions "$SNS_ARN" \
    --region "$REGION"
done

# Unhealthy target behind the ALB (fires during the fault simulation)
ALB_SUFFIX=$(echo "$ALB_ARN" | sed 's|.*loadbalancer/||')
TG_SUFFIX=$(echo "$TG_ARN" | sed 's|.*:||')
aws cloudwatch put-metric-alarm \
  --alarm-name "week4-unhealthy-host" \
  --alarm-description "At least one ALB target is unhealthy" \
  --namespace AWS/ApplicationELB --metric-name UnHealthyHostCount \
  --dimensions Name=LoadBalancer,Value="$ALB_SUFFIX" \
               Name=TargetGroup,Value="$TG_SUFFIX" \
  --statistic Maximum --period 60 \
  --evaluation-periods 1 --datapoints-to-alarm 1 \
  --threshold 1 --comparison-operator GreaterThanOrEqualToThreshold \
  --treat-missing-data notBreaching \
  --alarm-actions "$SNS_ARN" --ok-actions "$SNS_ARN" \
  --region "$REGION"
echo "Alarms created: week4-high-cpu-az1/az2, week4-status-check-az1/az2, week4-unhealthy-host"

echo "== 12. CloudWatch dashboard: week4-ops =="
ALARM_ARNS=$(aws cloudwatch describe-alarms --alarm-name-prefix "week4-" \
  --region "$REGION" --query 'MetricAlarms[].AlarmArn' --output text \
  | sed 's/\t/","/g')
cat > /tmp/week4-dashboard.json <<EOF
{
  "widgets": [
    {"type":"metric","x":0,"y":0,"width":12,"height":6,
     "properties":{"title":"EC2 CPU %","region":"$REGION","period":60,
       "metrics":[["AWS/EC2","CPUUtilization","InstanceId","$EC2_1"],
                  ["AWS/EC2","CPUUtilization","InstanceId","$EC2_2"]]}},
    {"type":"metric","x":12,"y":0,"width":12,"height":6,
     "properties":{"title":"ALB healthy / unhealthy hosts","region":"$REGION","period":60,
       "metrics":[["AWS/ApplicationELB","HealthyHostCount","LoadBalancer","$ALB_SUFFIX","TargetGroup","$TG_SUFFIX"],
                  ["AWS/ApplicationELB","UnHealthyHostCount","LoadBalancer","$ALB_SUFFIX","TargetGroup","$TG_SUFFIX"]]}},
    {"type":"metric","x":0,"y":6,"width":12,"height":6,
     "properties":{"title":"ALB requests","region":"$REGION","period":60,"stat":"Sum",
       "metrics":[["AWS/ApplicationELB","RequestCount","LoadBalancer","$ALB_SUFFIX"]]}},
    {"type":"metric","x":12,"y":6,"width":12,"height":6,
     "properties":{"title":"Memory % (CloudWatch agent)","region":"$REGION","period":60,
       "metrics":[["Week4/App","mem_used_percent","InstanceId","$EC2_1"],
                  ["Week4/App","mem_used_percent","InstanceId","$EC2_2"]]}},
    {"type":"alarm","x":0,"y":12,"width":24,"height":4,
     "properties":{"title":"Week 4 alarms","alarms":["$ALARM_ARNS"]}}
  ]
}
EOF
aws cloudwatch put-dashboard --dashboard-name week4-ops \
  --dashboard-body file:///tmp/week4-dashboard.json --region "$REGION" >/dev/null
echo "Dashboard: CloudWatch > Dashboards > week4-ops"

echo "== 13. Waiting for both targets healthy =="
for i in $(seq 1 30); do
  STATES=$(aws elbv2 describe-target-health --target-group-arn "$TG_ARN" \
    --region "$REGION" \
    --query 'TargetHealthDescriptions[].TargetHealth.State' --output text)
  echo "  attempt $i: $STATES"
  [ "$STATES" = "healthy	healthy" ] && break
  sleep 15
done

echo
echo "============================================================"
echo "Application URL:  http://$ALB_DNS"
echo "Ops check:        ./ops-check.sh http://$ALB_DNS $TG_ARN"
echo "Fault simulation: aws ssm send-command --instance-ids $EC2_1 --document-name AWS-RunShellScript --parameters 'commands=[\"systemctl stop nginx\"]' --region $REGION"
echo "Restore:          aws ssm send-command --instance-ids $EC2_1 --document-name AWS-RunShellScript --parameters 'commands=[\"systemctl start nginx\"]' --region $REGION"
echo "IDs saved in $IDS_FILE - run ./cleanup.sh after assessment."
echo "============================================================"
