#!/usr/bin/env bash
# Start the platform again after ops/pause.sh (DB first, then control plane, then agents).
. "$(dirname "$0")/lib.sh"
start=$(ts)
by_role() { aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=instance-state-name,Values=stopped" \
            "Name=tag:Role,Values=$1" --query 'Reservations[].Instances[].InstanceId' --output text; }
for role in nat postgres clickhouse k3s-server; do
  ids=$(by_role "$role")
  # shellcheck disable=SC2086
  [ -n "$ids" ] || continue
  # AWS sometimes has no spare t4g capacity in one AZ for a few minutes
  # (InsufficientInstanceCapacity): retry instead of giving up.
  for attempt in $(seq 1 20); do
    # shellcheck disable=SC2086
    if aws ec2 start-instances --instance-ids $ids >/dev/null; then break; fi
    log "$role: AWS has no capacity right now, retry $attempt/20 in 30 s"; sleep 30
  done
  # shellcheck disable=SC2086
  aws ec2 wait instance-running --instance-ids $ids; log "$role running"
done
ASG=$(tf_out agents_asg_name)
aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --min-size 2 --desired-capacity 2
URL=$(tf_out app_url)
until [ "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "$URL/readyz")" = 200 ]; do sleep 10; done
log "resumed and ready in $(elapsed "$start") s"
