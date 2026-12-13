#!/usr/bin/env bash
# Shared helpers for every ops script. Source it: . "$(dirname "$0")/lib.sh"
set -euo pipefail


PREFIX="${PREFIX:-ci-angelina-ivleva-0834}"
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-eu-central-1}}"
NS="${NS:-$PREFIX}"
# shellcheck disable=SC2034  # used by the scripts that source this file
APP="${PREFIX}-helpdesk"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF_DIR="$ROOT/terraform"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
need() { for c in "$@"; do command -v "$c" >/dev/null || die "missing tool: $c"; done; }

tf_out() { terraform -chdir="$TF_DIR" output -raw "$1"; }
tf_out_json() { terraform -chdir="$TF_DIR" output -json "$1"; }

# Instance id by Role / Node tag (works even without local Terraform state).
instance_by_tag() { # instance_by_tag Role k3s-server   |  instance_by_tag Node pg_a
  aws ec2 describe-instances \
    --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:$1,Values=$2" "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}'
}

# Run a shell script on an instance through SSM Run Command (no SSH) and print its output.
ssm_run() { # ssm_run <instance-id> <script-text> [timeout-seconds]
  local id="$1" script="$2" timeout="${3:-600}" cmd status
  cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
        --timeout-seconds "$timeout" --comment "$PREFIX ops" \
        --parameters "$(jq -n --arg s "$script" '{commands: [$s], executionTimeout: ["'"$timeout"'"]}')" \
        --query Command.CommandId --output text)
  while :; do
    sleep 3
    status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
             --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending|InProgress|Delayed) continue ;; esac
    break
  done
  aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
    --query '[StandardOutputContent,StandardErrorContent]' --output text
  [ "$status" = "Success" ] || die "remote command $cmd on $id ended with $status"
}

# kubectl on the k3s server through SSM (the API is not exposed publicly).
kctl() { ssm_run "$(instance_by_tag Role k3s-server)" "k3s kubectl $*"; }

# Current PostgreSQL roles: sets PG_PRIMARY / PG_REPLICA instance ids.
# shellcheck disable=SC2034
pg_roles() {
  local a b
  a=$(instance_by_tag Node pg_a); b=$(instance_by_tag Node pg_b)
  if [ "$(ssm_run "$a" "sudo -u postgres psql -Atc 'select pg_is_in_recovery()'" 60 | head -n1 | tr -d '[:space:]')" = f ]; then
    PG_PRIMARY=$a; PG_REPLICA=$b
  else
    PG_PRIMARY=$b; PG_REPLICA=$a
  fi
}

ts() { date +%s; }
elapsed() { echo $(( $(ts) - $1 )); }
