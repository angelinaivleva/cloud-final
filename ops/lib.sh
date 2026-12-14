#!/usr/bin/env bash
# Shared helpers for every ops script. Source it: . "$(dirname "$0")/lib.sh"
# Also safe to source in an interactive shell (". ops/lib.sh" then kctl ...):
# strict mode and exit-on-error apply to scripts only, so a typo never closes CloudShell.
[[ $- == *i* ]] || set -euo pipefail


PREFIX="${PREFIX:-ci-angelina-ivleva-0834}"
REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-eu-central-1}}"
NS="${NS:-$PREFIX}"
# shellcheck disable=SC2034  # used by the scripts that source this file
APP="${PREFIX}-helpdesk"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF_DIR="$ROOT/terraform"
export AWS_REGION="$REGION" AWS_DEFAULT_REGION="$REGION"
# never open the AWS CLI pager (less): long output would wait for "q" forever
export AWS_PAGER=""

log()  { printf '\033[1;34m[%s]\033[0m %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; if [[ $- == *i* ]]; then return 1; else exit 1; fi; }
need() { for c in "$@"; do command -v "$c" >/dev/null || die "missing tool: $c"; done; }

# terraform wrapper: with TF_DATA_ROOT set (e.g. in AWS CloudShell, whose 1 GB home
# is too small for the AWS provider), each stack keeps .terraform under it.
tf() {
  local dir="$1"; shift
  if [ -n "${TF_DATA_ROOT:-}" ]; then
    TF_DATA_DIR="$TF_DATA_ROOT/$(basename "$dir")" terraform -chdir="$dir" "$@"
  else
    terraform -chdir="$dir" "$@"
  fi
}
tf_out() { tf "$TF_DIR" output -raw "$1"; }
tf_out_json() { tf "$TF_DIR" output -json "$1"; }

# Instance id by Role / Node tag (works even without local Terraform state).
instance_by_tag() { # instance_by_tag Role k3s-server   |  instance_by_tag Node pg_a
  aws ec2 describe-instances \
    --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:$1,Values=$2" "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}'
}

# Run a shell script on an instance through SSM Run Command (no SSH) and print its output.
ssm_run() { # ssm_run <instance-id> <script-text> [timeout-seconds]
  local id="$1" script="$2" timeout="${3:-600}" cmd status
  local waited=0
  # fails (instead of hanging) while the instance's SSM agent is not registered yet
  cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
        --timeout-seconds "$timeout" --comment "$PREFIX ops" \
        --parameters "$(jq -n --arg s "$script" '{commands: ["bash -c " + ($s|@sh)], executionTimeout: ["'"$timeout"'"]}')" \
        --query Command.CommandId --output text) || { die "SSM cannot reach $id yet"; return 1; }
  [ -n "$cmd" ] || { die "SSM send-command returned no id"; return 1; }
  while :; do
    sleep 3; waited=$((waited + 3))
    status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
             --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending|InProgress|Delayed) [ "$waited" -lt $((timeout + 120)) ] && continue ;; esac
    break
  done
  # stdout -> stdout, stderr -> stderr (one text query for both would glue a TAB
  # onto the last stdout line and break callers that compare values)
  local out err
  out=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
        --query StandardOutputContent --output text)
  err=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
        --query StandardErrorContent --output text)
  [ -n "$out" ] && printf '%s\n' "$out"
  [ -n "$err" ] && printf '%s\n' "$err" >&2
  [ "$status" = "Success" ] || { die "remote command $cmd on $id ended with $status"; return 1; }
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
