#!/usr/bin/env bash
# Deploy one image tag to the cluster (used by CD and by hand):
#   ops/deploy.sh <image-tag>
# render -> upload to the artifacts bucket -> SSM Run Command on the k3s server.
. "$(dirname "$0")/lib.sh"
TAG="${1:?usage: deploy.sh <image-tag>}"
start=$(ts)
bundle=$("$ROOT/ops/render-bundle.sh" "$TAG" | tail -n1)
uri="s3://$PREFIX-artifacts/deploy/$(basename "$bundle")"
aws s3 cp "$bundle" "$uri" --only-show-errors
server=$(instance_by_tag Role k3s-server)
[ -n "$server" ] || die "k3s server not found (is the platform up?)"
log "deploying $TAG on $server"
ssm_run "$server" "aws s3 cp $uri - | tar xzO ./remote-deploy.sh > /tmp/remote-deploy.sh && bash /tmp/remote-deploy.sh $uri" 900
log "deployed $TAG in $(elapsed "$start") s"
