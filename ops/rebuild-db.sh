#!/usr/bin/env bash
# Recreate BOTH PostgreSQL nodes from scratch (new instances AND new, empty data
# volumes) so the first-boot bootstrap runs cleanly: primary -> roles, database,
# slot, first full backup; replica -> base backup from the primary.
# Only for a fresh platform with no data worth keeping (it wipes the database).
. "$(dirname "$0")/lib.sh"
need terraform aws jq
# the new cluster gets a new system id, so the old pgBackRest stanza would not match
bucket=$(tf_out_json buckets | jq -r .backups)
log "clearing the pgBackRest repository s3://$bucket/pgbackrest"
aws s3 rm "s3://$bucket/pgbackrest" --recursive --only-show-errors || true
log "recreating pg_a + pg_b and their data volumes (database is wiped)"
tf "$TF_DIR" apply -input=false -auto-approve \
  -replace='module.database.aws_ebs_volume.data["pg_a"]' \
  -replace='module.database.aws_ebs_volume.data["pg_b"]' \
  -replace='module.database.aws_instance.pg["pg_a"]' \
  -replace='module.database.aws_instance.pg["pg_b"]'
log "waiting for streaming replication (first boot takes ~5-10 min)"
for i in $(seq 1 40); do
  a=$(instance_by_tag Node pg_a)
  out=$( (ssm_run "$a" "sudo -u postgres psql -Atc \"select state from pg_stat_replication\"" 60) 2>/dev/null || true)
  if grep -q streaming <<<"$out"; then log "replication is streaming"; exit 0; fi
  log "not streaming yet ($i/40)"; sleep 20
done
die "replication not streaming after ~15 min; run: ssm_run \$(instance_by_tag Node pg_b) 'tail -n 30 /var/log/$PREFIX-bootstrap.log'"
