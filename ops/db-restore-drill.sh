#!/usr/bin/env bash
# Restore test, timed against RTO (30 min): restore the latest pgBackRest
# backup + WAL from S3 into a scratch directory on the replica VM, start it
# on port 5433, count tickets, compare with production, clean up.
#   ops/db-restore-drill.sh                       # latest point
#   ops/db-restore-drill.sh "2026-12-14 10:00:00+00"   # point-in-time
. "$(dirname "$0")/lib.sh"
TARGET="${1:-}"
pg_roles; PRIMARY=$PG_PRIMARY; REPLICA=$PG_REPLICA
prod=$(ssm_run "$PRIMARY" "sudo -u postgres psql -d helpdesk -Atc 'select count(*) from items'" 60 | head -n1)
log "tickets in production: $prod"
start=$(ts)
ssm_run "$REPLICA" "set -euo pipefail
D=/var/lib/postgresql/restore-drill
rm -rf \$D; install -d -o postgres -g postgres -m 0700 \$D
sudo -u postgres pgbackrest --stanza=main info
sudo -u postgres pgbackrest --stanza=main --pg1-path=\$D --archive-mode=off ${TARGET:+--type=time --target=\"$TARGET\"} --target-action=promote restore
cat > \$D/postgresql.conf <<C
port = 5433
listen_addresses = ''
unix_socket_directories = '/tmp'
archive_mode = off
hot_standby = on
shared_buffers = 64MB
C
printf 'local all all peer\n' > \$D/pg_hba.conf
chown postgres:postgres \$D/postgresql.conf \$D/pg_hba.conf
sudo -u postgres /usr/lib/postgresql/18/bin/pg_ctl -D \$D -l /tmp/restore-drill.log -w -t 900 start
until sudo -u postgres psql -h /tmp -p 5433 -Atc 'select not pg_is_in_recovery()' | grep -q t; do sleep 2; done
echo restored_tickets=\$(sudo -u postgres psql -h /tmp -p 5433 -d helpdesk -Atc 'select count(*) from items')
sudo -u postgres psql -h /tmp -p 5433 -d helpdesk -Atc 'select max(created_at) as newest_ticket from items'
sudo -u postgres /usr/lib/postgresql/18/bin/pg_ctl -D \$D -m fast stop
rm -rf \$D" 1800
took=$(elapsed "$start")
echo "RESULT restore_seconds=$took rto_budget=1800 production_tickets=$prod"
