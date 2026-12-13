#!/usr/bin/env bash
# Bring the whole platform up from nothing (timed):
#   ops/up.sh   -> state bucket, secrets, terraform apply, first deploy
. "$(dirname "$0")/lib.sh"
need terraform aws jq
start=$(ts)
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
STATE_BUCKET="$PREFIX-tfstate-$ACCOUNT"
if ! aws s3api head-bucket --bucket "$STATE_BUCKET" 2>/dev/null; then
  log "bootstrapping the Terraform state bucket"
  tf "$TF_DIR/bootstrap" init -input=false
  tf "$TF_DIR/bootstrap" apply -input=false -auto-approve
fi
"$ROOT/ops/bootstrap-secrets.sh"
tf "$TF_DIR" init -input=false -backend-config="bucket=$STATE_BUCKET"
tf "$TF_DIR" apply -input=false -auto-approve
log "infrastructure ready after $(elapsed "$start") s; waiting for the k3s server"
server=$(tf_out k3s_server_instance_id)
for i in $(seq 1 45); do   # up to ~15 min: first boot installs packages + k3s
  if (ssm_run "$server" "k3s kubectl get nodes" 60 >/dev/null 2>&1); then break; fi
  log "k3s server not ready yet ($i/45)"; sleep 20
done
if [ -n "${TAG:-}" ]; then "$ROOT/ops/deploy.sh" "$TAG"; fi
log "platform up in $(elapsed "$start") s  ->  $(tf_out app_url)"
