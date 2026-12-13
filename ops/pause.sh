#!/usr/bin/env bash
# Cost optimization: stop the platform outside working/demo hours without
# destroying it. Agents scale to 0, the VMs stop (EBS + ALB keep billing,
# ~$1.1/day instead of ~$3.7/day). Resume with ops/resume.sh.
. "$(dirname "$0")/lib.sh"
ASG=$(tf_out agents_asg_name)
aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --min-size 0 --desired-capacity 0
ids=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=instance-state-name,Values=running" \
      "Name=tag:Role,Values=k3s-server,postgres,clickhouse,nat" --query 'Reservations[].Instances[].InstanceId' --output text)
# shellcheck disable=SC2086
[ -n "$ids" ] && aws ec2 stop-instances --instance-ids $ids --query 'StoppingInstances[].InstanceId' --output text
log "paused (agents 0, VMs stopping)"
