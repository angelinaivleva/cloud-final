#!/usr/bin/env bash
# Render the Kubernetes manifests for one release into a tarball:
#   ops/render-bundle.sh <image-tag> [out-dir]
# Placeholders (__X__) are replaced here, so the repo stays account-agnostic.
. "$(dirname "$0")/lib.sh"
need kustomize aws jq
TAG="${1:?usage: render-bundle.sh <image-tag>}"
OUT="${2:-$ROOT/dist}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REPO="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com/$PREFIX/helpdesk"
SHA="${GIT_SHA:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}"
VERSION="${APP_VERSION:-$TAG}"
CAUSE="${CHANGE_CAUSE:-deploy $TAG by ${GITHUB_ACTOR:-$USER} at $(date -u +%FT%TZ)}"

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
kustomize build "$ROOT/k8s/platform/charts" > "$work/01-charts.yaml"
kustomize build "$ROOT/k8s/platform/config" > "$work/02-config.yaml"
kustomize build "$ROOT/k8s/app"             > "$work/03-app.yaml"
cp "$ROOT/ops/remote-deploy.sh" "$work/"
sed -i \
  -e "s#__AWS_REGION__#$REGION#g" \
  -e "s#__AWS_ACCOUNT_ID__#$ACCOUNT#g" \
  -e "s#__ECR_REPOSITORY__#$REPO#g" \
  -e "s#__IMAGE_TAG__#$TAG#g" \
  -e "s#__APP_VERSION__#$VERSION#g" \
  -e "s#__GIT_SHA__#$SHA#g" \
  -e "s#__CHANGE_CAUSE__#$CAUSE#g" \
  "$work"/*.yaml
if grep -n '__[A-Z_]*__' "$work"/*.yaml; then die "unreplaced placeholder"; fi
mkdir -p "$OUT"
tar czf "$OUT/bundle-$TAG.tgz" -C "$work" .
log "rendered $OUT/bundle-$TAG.tgz (image $REPO:$TAG)"
echo "$OUT/bundle-$TAG.tgz"
