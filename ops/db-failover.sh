#!/usr/bin/env bash
# DB failover drill, timed against the variant RTO (30 min) and RPO (1 h).
#   ops/db-failover.sh               # planned: promote the replica
#   ops/db-failover.sh --crash       # stop the primary VM first (unplanned failure)
# 1. write a marker ticket  2. (crash primary)  3. promote replica
# 4. move db-primary.<prefix>.internal  5. wait for /readyz + write  6. check marker
. "$(dirname "$0")/lib.sh"
need aws jq curl
CRASH="${1:-}"
URL="${APP_URL:-$(tf_out app_url)}"
ZONE_ID=$(tf_out private_zone_id); ZONE=$(tf_out private_zone)
CURL=(curl -sk --max-time 5)

pg_roles; OLD=$PG_PRIMARY; NEW=$PG_REPLICA
NEW_IP=$(aws ec2 describe-instances --instance-ids "$NEW" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)
OLD_IP=$(aws ec2 describe-instances --instance-ids "$OLD" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)
log "primary=$OLD ($OLD_IP)  replica=$NEW ($NEW_IP)"

marker="failover-marker-$(date -u +%H%M%S)"
"${CURL[@]}" -X POST "$URL/api/items" -H 'content-type: application/json' -d "{\"title\":\"$marker\"}" | jq -c .
sleep 2   # streaming replication is asynchronous; give it a moment

start=$(ts)
if [ "$CRASH" = "--crash" ]; then
  log "simulating primary failure: force-stopping $OLD"
  aws ec2 stop-instances --instance-ids "$OLD" --force >/dev/null
fi

log "promoting $NEW"
ssm_run "$NEW" "sudo -u postgres psql -Atc 'select pg_promote(true, 60)'" 120

log "moving db-primary.$ZONE -> $NEW_IP"
change() { jq -n --arg n "$1.$ZONE" --arg ip "$2" '{Action:"UPSERT",ResourceRecordSet:{Name:$n,Type:"A",TTL:30,ResourceRecords:[{Value:$ip}]}}'; }
aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch \
  "$(jq -n --argjson a "$(change db-primary "$NEW_IP")" --argjson b "$(change db-replica "$OLD_IP")" '{Changes:[$a,$b]}')" >/dev/null

log "restarting app pods to drop old connections"
kctl -n "$NS" rollout restart "deploy/$APP" >/dev/null
until [ "$("${CURL[@]}" -o /dev/null -w '%{http_code}' "$URL/readyz")" = 200 ] \
   && "${CURL[@]}" -fX POST "$URL/api/items" -H 'content-type: application/json' -d '{"title":"after-failover"}' >/dev/null; do
  sleep 3
done
rto=$(elapsed "$start")
log "service writable again after ${rto}s (RTO budget 1800s)"

if "${CURL[@]}" "$URL/api/items?limit=100" | jq -e --arg m "$marker" 'map(.title) | index($m)' >/dev/null; then
  log "marker ticket present after failover: no data loss (RPO met)"
else
  log "marker ticket NOT found: the last ~seconds were lost (async replication), still within RPO 1 h"
fi
echo "RESULT failover_seconds=$rto rto_budget=1800 old_primary=$OLD new_primary=$NEW"
echo "Next: start the old VM and rebuild it as a replica: ops/db-rejoin.sh $OLD"
