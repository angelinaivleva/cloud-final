#!/usr/bin/env bash
# Network evidence: the database answers ONLY from the app tier.
. "$(dirname "$0")/lib.sh"
PG_IP=$(tf_out_json postgres_private_ips | jq -r .pg_a)
ALB=$(tf_out alb_dns_name)
echo "== 1. DB VMs have no public IP"
aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Role,Values=postgres,clickhouse" \
  --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,PrivateIpAddress,PublicIpAddress]' --output table
echo "== 2. from the internet (this laptop) to the ALB on 5432: expect timeout/refused"
timeout 6 bash -c "</dev/tcp/$ALB/5432" && echo "OPEN (BAD)" || echo "blocked (good)"
echo "== 3. from the PUBLIC tier (NAT instance) to $PG_IP:5432: expect blocked by db-sg"
ssm_run "$(tf_out nat_instance_id)" "timeout 5 bash -c '</dev/tcp/$PG_IP/5432' && echo 'OPEN (BAD)' || echo 'blocked (good)'" 60
echo "== 4. from the APP tier (k3s server) to $PG_IP:5432: expect open"
ssm_run "$(instance_by_tag Role k3s-server)" "timeout 5 bash -c '</dev/tcp/$PG_IP/5432' && echo 'open (expected)' || echo 'blocked (unexpected)'" 60
echo "== 5. security group rules on db-sg"
aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$(aws ec2 describe-security-groups --filters Name=group-name,Values=$PREFIX-db-sg --query 'SecurityGroups[0].GroupId' --output text)" \
  --query 'SecurityGroupRules[?IsEgress==`false`].[FromPort,ToPort,ReferencedGroupInfo.GroupId,CidrIpv4,Description]' --output table
