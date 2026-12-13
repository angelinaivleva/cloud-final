#!/usr/bin/env bash
# Re-connect this shell to the remote Terraform state (run once per new
# CloudShell / laptop session before any other ops script).
. "$(dirname "$0")/lib.sh"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
tf "$TF_DIR" init -input=false -reconfigure -backend-config="bucket=$PREFIX-tfstate-$ACCOUNT" >/dev/null
log "connected to state bucket $PREFIX-tfstate-$ACCOUNT"
tf "$TF_DIR" output app_url 2>/dev/null || log "(no outputs yet: the stack is not applied)"
