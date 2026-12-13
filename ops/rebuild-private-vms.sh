#!/usr/bin/env bash
# Recreate the private VMs so their first-boot scripts run again.
# Use after the NAT instance was broken on first boot (cloud-final failed,
# "SSM Agent ... i/o timeout"): those VMs never installed their software.
# Data volumes are separate EBS volumes and are kept.
. "$(dirname "$0")/lib.sh"
need terraform aws
log "replacing NAT (if changed), k3s server, both Postgres nodes and ClickHouse"
tf "$TF_DIR" apply -input=false -auto-approve \
  -replace='module.k3s.aws_instance.server' \
  -replace='module.database.aws_instance.pg["pg_a"]' \
  -replace='module.database.aws_instance.pg["pg_b"]' \
  -replace='module.clickhouse.aws_instance.ch'
asg=$(tf_out agents_asg_name)
log "rolling the k3s agents in $asg"
aws autoscaling start-instance-refresh --auto-scaling-group-name "$asg" \
  --preferences '{"MinHealthyPercentage":0,"InstanceWarmup":60}' >/dev/null || true
server=$(tf_out k3s_server_instance_id)
for i in $(seq 1 45); do
  if (ssm_run "$server" "k3s kubectl get nodes" 60 >/dev/null 2>&1); then
    log "k3s server is up"; exit 0
  fi
  log "k3s server not ready yet ($i/45)"; sleep 20
done
die "k3s server still not reachable after 15 min; paste: aws ec2 get-console-output --instance-id $server --latest --output text | tail -n 40"
