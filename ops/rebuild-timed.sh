#!/usr/bin/env bash
# IaC reproducibility drill: destroy, then apply again from scratch, timed.
. "$(dirname "$0")/lib.sh"
TAG="${1:?usage: rebuild-timed.sh <image-tag-to-redeploy>}"
t0=$(ts)
"$ROOT/ops/down.sh"; t1=$(ts)
TAG="$TAG" "$ROOT/ops/up.sh"; t2=$(ts)
curl -sk "$(tf_out app_url)/info" | jq .
echo "RESULT destroy_s=$((t1 - t0)) apply_and_deploy_s=$((t2 - t1)) total_s=$((t2 - t0))"
