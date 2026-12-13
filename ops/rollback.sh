#!/usr/bin/env bash
# Roll the app back to the previous (or a given) ReplicaSet revision:
#   ops/rollback.sh            # previous revision
#   ops/rollback.sh 3          # revision 3 from `rollout history`
. "$(dirname "$0")/lib.sh"
REV="${1:-}"
server=$(instance_by_tag Role k3s-server)
start=$(ts)
ssm_run "$server" "set -e
k3s kubectl -n $NS rollout history deploy/$APP
k3s kubectl -n $NS rollout undo deploy/$APP ${REV:+--to-revision=$REV}
k3s kubectl -n $NS rollout status deploy/$APP --timeout=300s
k3s kubectl -n $NS rollout history deploy/$APP | tail -n 4
k3s kubectl -n $NS get deploy/$APP -o jsonpath='{.spec.template.spec.containers[0].image}'; echo"
log "rollback finished in $(elapsed "$start") s"
