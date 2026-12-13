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
  terraform -chdir="$TF_DIR/bootstrap" init -input=false
  terraform -chdir="$TF_DIR/bootstrap" apply -input=false -auto-approve
fi
"$ROOT/ops/bootstrap-secrets.sh"
terraform -chdir="$TF_DIR" init -input=false -backend-config="bucket=$STATE_BUCKET"
terraform -chdir="$TF_DIR" apply -input=false -auto-approve
log "infrastructure ready after $(elapsed "$start") s; waiting for the k3s server"
server=$(tf_out k3s_server_instance_id)
until ssm_run "$server" "k3s kubectl get nodes" 60 >/dev/null 2>&1; do sleep 20; done
if [ -n "${TAG:-}" ]; then "$ROOT/ops/deploy.sh" "$TAG"; fi
log "platform up in $(elapsed "$start") s  ->  $(tf_out app_url)"
