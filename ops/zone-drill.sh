#!/usr/bin/env bash
# Zone / node failure drill. While a probe hits the ALB every second:
#   ops/zone-drill.sh pod            # delete one app pod (self-healing)
#   ops/zone-drill.sh node           # terminate one agent VM (ASG replaces it)
#   ops/zone-drill.sh zone [az]      # lose every agent in one AZ (default eu-central-1a)
# Output: failed probes, time until pods are Ready again, where pods ended up.
. "$(dirname "$0")/lib.sh"
MODE="${1:-node}"; AZ="${2:-${REGION}a}"
URL="${APP_URL:-$(tf_out app_url)}"
ASG=$(tf_out agents_asg_name)
probe_log=$(mktemp)
( while :; do curl -sk -o /dev/null -w '%{http_code}\n' --max-time 3 "$URL/readyz" >> "$probe_log" || echo 000 >> "$probe_log"; sleep 1; done ) &
PROBE=$!; trap 'kill $PROBE 2>/dev/null || true' EXIT

echo "== before"; kctl get nodes -L topology.kubernetes.io/zone; kctl -n "$NS" get pods -o wide
start=$(ts)
case "$MODE" in
  pod)
    pod=$(kctl -n "$NS" get pods -l app.kubernetes.io/name=helpdesk -o name | head -n1)
    log "deleting $pod"; kctl -n "$NS" delete "$pod" --wait=false ;;
  node|zone)
    filters=("Name=tag:aws:autoscaling:groupName,Values=$ASG" "Name=instance-state-name,Values=running")
    [ "$MODE" = zone ] && filters+=("Name=availability-zone,Values=$AZ")
    ids=$(aws ec2 describe-instances --filters "${filters[@]}" --query 'Reservations[].Instances[].InstanceId' --output text)
    [ "$MODE" = node ] && ids=$(echo "$ids" | awk '{print $1}')
    [ -n "$ids" ] || die "no agents found"
    if [ "$MODE" = zone ]; then
      log "zone drill: cordoning the server too if it is in $AZ, terminating agents: $ids"
      for n in $(kctl get nodes -l topology.kubernetes.io/zone="$AZ" -o name); do kctl cordon "$n"; done
    fi
    for id in $ids; do
      ip=$(aws ec2 describe-instances --instance-ids "$id" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)
      dead_nodes="${dead_nodes:-} ip-${ip//./-}"
      log "terminating $id"
      aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$id" --no-should-decrement-desired-capacity >/dev/null
    done ;;
  *) die "mode must be pod|node|zone" ;;
esac

if [ -n "${dead_nodes:-}" ]; then
  # an instance needs a while to shut down: first wait until Kubernetes has
  # actually lost the node(s), otherwise we would measure nothing
  log "waiting for Kubernetes to notice the lost node(s):$dead_nodes"
  for _ in $(seq 1 60); do
    lost=1
    for n in $dead_nodes; do
      st=$(kctl get node "$n" --no-headers 2>/dev/null | awk '{print $2}' | tr -d '[:space:]' || true)
      case "$st" in ""|NotReady*) ;; *) lost=0 ;; esac
    done
    [ "$lost" = 1 ] && break
    sleep 5
  done
  log "node(s) lost after $(elapsed "$start") s"
fi
log "waiting until the deployment is fully available again (no pod left on a lost node)"
for _ in $(seq 1 120); do
  ready=$(kctl -n "$NS" get deploy "$APP" -o jsonpath='{.status.availableReplicas}/{.spec.replicas}' | head -n1 | tr -d '[:space:]')
  on_dead=0
  if [ -n "${dead_nodes:-}" ]; then
    pods=$(kctl -n "$NS" get pods -l app.kubernetes.io/name=helpdesk -o wide --no-headers 2>/dev/null || true)
    for n in $dead_nodes; do grep -q " $n " <<<"$pods" && on_dead=1; done
  fi
  [ "${ready%/*}" = "${ready#*/}" ] && [ "${ready%/*}" != "" ] && [ "$on_dead" = 0 ] && [ "$(elapsed "$start")" -gt 20 ] && break
  sleep 5
done
took=$(elapsed "$start")
sleep 5; kill $PROBE 2>/dev/null || true
total=$(wc -l < "$probe_log"); bad=$(grep -vc '^200$' "$probe_log" || true)
echo "== after"; kctl get nodes -L topology.kubernetes.io/zone; kctl -n "$NS" get pods -o wide
[ "$MODE" = zone ] && for n in $(kctl get nodes -l topology.kubernetes.io/zone="$AZ" -o name); do kctl uncordon "$n"; done
echo "RESULT mode=$MODE recovered_after_s=$took probes=$total failed_probes=$bad"
