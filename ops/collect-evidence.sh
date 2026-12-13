#!/usr/bin/env bash
# Save the command outputs the report refers to into evidence/<timestamp>/.
. "$(dirname "$0")/lib.sh"
dir="$ROOT/evidence/$(date -u +%Y%m%dT%H%M%SZ)"; mkdir -p "$dir"
server=$(instance_by_tag Role k3s-server)
run() { local name="$1"; shift; log "$name"; { echo "\$ $*"; "$@"; } > "$dir/$name.txt" 2>&1 || true; }
run nodes-by-zone   kctl get nodes -o wide -L topology.kubernetes.io/zone
run pods-wide       kctl get pods -A -o wide
run app-objects     kctl -n "$NS" get deploy,rs,svc,ingress,hpa,pdb,externalsecret,secret
run hpa-describe    kctl -n "$NS" describe hpa "$APP"
run rollout-history kctl -n "$NS" rollout history "deploy/$APP"
run open-ports-server ssm_run "$server" "ss -tulpn"
run k3s-etcd-snapshots ssm_run "$server" "k3s etcd-snapshot list"
pg_roles
run pg-replication  ssm_run "$PG_PRIMARY" "sudo -u postgres psql -xc 'select client_addr, application_name, state, sync_state, write_lag, replay_lag from pg_stat_replication'"
run pg-backups      ssm_run "$PG_PRIMARY" "sudo -u postgres pgbackrest --stanza=main info"
run pg-open-ports   ssm_run "$PG_PRIMARY" "ss -tulpn"
run pg-hardening    ssm_run "$PG_PRIMARY" "systemctl is-active ssh || true; ps -o user,comm -C postgres | head -3; lsblk -f; df -h /var/lib/postgresql"
run tg-health       aws elbv2 describe-target-health --target-group-arn "$(aws elbv2 describe-target-groups --names "$PREFIX-tg" --query 'TargetGroups[0].TargetGroupArn' --output text)"
run alarms          aws cloudwatch describe-alarms --alarm-name-prefix "$PREFIX" --query 'MetricAlarms[].[AlarmName,StateValue,Threshold]' --output table
run snapshots       aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PREFIX" --query 'Snapshots[].[SnapshotId,VolumeId,StartTime]' --output table
run bucket-settings bash -c "for b in attachments backups artifacts; do echo == \$b; aws s3api get-bucket-versioning --bucket $PREFIX-\$b; aws s3api get-public-access-block --bucket $PREFIX-\$b; aws s3api get-bucket-encryption --bucket $PREFIX-\$b; aws s3api get-bucket-lifecycle-configuration --bucket $PREFIX-\$b; done"
run ssm-params      aws ssm describe-parameters --parameter-filters "Key=Name,Option=BeginsWith,Values=/$PREFIX/" --query 'Parameters[].[Name,Type]' --output table
run app-info        curl -sk "$(tf_out app_url)/info"
log "saved to $dir"
