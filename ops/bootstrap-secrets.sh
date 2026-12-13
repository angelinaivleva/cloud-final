#!/usr/bin/env bash
# Create every secret of the platform in SSM Parameter Store (SecureString,
# AWS-managed KMS key). Values are generated here, sent straight to SSM and
# never written to disk, git, Terraform state or user-data.
#   ops/bootstrap-secrets.sh            # create the missing ones
#   ops/bootstrap-secrets.sh --rotate db/app_rw_password   # new value for one
. "$(dirname "$0")/lib.sh"
need aws python3

PARAMS=(
  app/secret_key
  db/admin_password db/app_rw_password db/app_ro_password db/replication_password db/monitor_password
  pgbackrest/cipher_pass
  clickhouse/default_password clickhouse/analytics_password clickhouse/analyst_password
  k3s/token
  grafana/admin_password
)

put() { # put <name> <overwrite:true|false>
  local name="/$PREFIX/$1" value
  if [ "$1" = app/secret_key ]; then
    value=$(python3 -c 'import secrets; print(secrets.token_urlsafe(48))')
  else
    value=$(python3 "$ROOT/ops/gen-password.py")
  fi
  local extra=()
  [ "$2" = true ] && extra=(--overwrite)
  aws ssm put-parameter --name "$name" --type SecureString --value "$value" \
    "${extra[@]}" --tier Standard >/dev/null
  log "stored $name"
}

if [ "${1:-}" = "--rotate" ]; then
  [ -n "${2:-}" ] || die "usage: $0 --rotate <param>"
  put "$2" true
  log "Rotated. Next: see docs/runbooks.md#rotation (apply on the DB, then ESO refresh + rollout restart)"
  exit 0
fi

for p in "${PARAMS[@]}"; do
  if aws ssm get-parameter --name "/$PREFIX/$p" >/dev/null 2>&1; then
    log "exists  /$PREFIX/$p"
  else
    put "$p" false
  fi
done
aws ssm describe-parameters --parameter-filters "Key=Name,Option=BeginsWith,Values=/$PREFIX/" \
  --query 'Parameters[].[Name,Type,LastModifiedDate]' --output table
