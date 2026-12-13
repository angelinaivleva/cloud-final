#!/usr/bin/env bash
# Run the spiky k6 test against the ALB and record HPA / nodes every 15 s.
. "$(dirname "$0")/lib.sh"
URL="${APP_URL:-$(tf_out app_url)}"
mkdir -p "$ROOT/evidence"; out="$ROOT/evidence/load-$(date -u +%Y%m%dT%H%M%SZ)"
( while :; do { date -u +%T; kctl -n "$NS" get hpa; kctl get nodes --no-headers | wc -l; } >> "$out-hpa.log" 2>&1; sleep 15; done ) &
W=$!; trap 'kill $W 2>/dev/null || true' EXIT
if command -v k6 >/dev/null; then
  k6 run -e URL="$URL" --summary-export "$out-summary.json" "$ROOT/ops/load-test.js"
else
  docker run --rm -i -v "$ROOT/ops:/s:ro" -v "$ROOT/evidence:/e" grafana/k6 run -e URL="$URL" \
    --summary-export "/e/$(basename "$out")-summary.json" /s/load-test.js
fi
log "HPA/node timeline: $out-hpa.log  (graphs: Grafana dashboard 'Helpdesk app' + CloudWatch '$PREFIX-overview')"
