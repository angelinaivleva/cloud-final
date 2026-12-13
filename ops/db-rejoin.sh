#!/usr/bin/env bash
# Rebuild a former primary as a streaming replica of the current primary.
#   ops/db-rejoin.sh <instance-id>
. "$(dirname "$0")/lib.sh"
ID="${1:?instance id of the node to rebuild}"
aws ec2 start-instances --instance-ids "$ID" >/dev/null || true
aws ec2 wait instance-status-ok --instance-ids "$ID"
NODE=$(aws ec2 describe-instances --instance-ids "$ID" --query 'Reservations[0].Instances[0].Tags[?Key==`Node`].Value' --output text)
PRIMARY_IP=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:Role,Values=postgres" "Name=instance-state-name,Values=running" \
  --query "Reservations[].Instances[?InstanceId!='$ID'].PrivateIpAddress" --output text)
PRIMARY_ID=$(aws ec2 describe-instances --filters "Name=private-ip-address,Values=$PRIMARY_IP" --query 'Reservations[0].Instances[0].InstanceId' --output text)
log "rebuilding $NODE ($ID) from primary $PRIMARY_IP"
ssm_run "$PRIMARY_ID" "sudo -u postgres psql -Atc \"select pg_create_physical_replication_slot('$NODE') where not exists (select 1 from pg_replication_slots where slot_name='$NODE')\"" 60
ssm_run "$ID" "set -euo pipefail
PGDATA=/var/lib/postgresql/18/main
systemctl stop postgresql@18-main || true
mv \$PGDATA /var/lib/postgresql/old-\$(date +%s)
install -d -o postgres -g postgres -m 0700 \$PGDATA
PW=\$(aws ssm get-parameter --with-decryption --name /$PREFIX/db/replication_password --query Parameter.Value --output text)
sudo -u postgres env PGPASSWORD=\"\$PW\" pg_basebackup -d 'host=$PRIMARY_IP user=replicator sslmode=require application_name=$NODE' -D \$PGDATA -X stream -R -S $NODE -c fast
systemctl start postgresql@18-main
sleep 3
sudo -u postgres psql -Atc 'select pg_is_in_recovery(), status, sender_host from pg_stat_wal_receiver'
rm -rf /var/lib/postgresql/old-*" 1800
log "$NODE is a replica again"
