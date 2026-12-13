#!/usr/bin/env bash
# Tear everything down (timed) and prove nothing billable is left.
. "$(dirname "$0")/lib.sh"
start=$(ts)
terraform -chdir="$TF_DIR" destroy -input=false -auto-approve
log "destroy finished in $(elapsed "$start") s"
"$ROOT/ops/leftovers.sh"
