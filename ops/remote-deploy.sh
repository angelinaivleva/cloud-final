#!/usr/bin/env bash
# Runs ON the k3s server (via SSM Run Command): applies a rendered bundle.
# Gated by readiness: if the new pods never become Ready, roll back automatically.
set -euo pipefail
BUNDLE_URI="${1:?s3 uri}"
NS="ci-angelina-ivleva-0834"
APP="ci-angelina-ivleva-0834-helpdesk"
K="k3s kubectl"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
aws s3 cp "$BUNDLE_URI" - | tar xz -C "$work"

echo "== stage 1: platform charts"
$K apply -f "$work/01-charts.yaml"
for crd in externalsecrets.external-secrets.io clustersecretstores.external-secrets.io \
           servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com; do
  for _ in $(seq 1 60); do $K get crd "$crd" >/dev/null 2>&1 && break; sleep 5; done
  $K wait --for condition=established "crd/$crd" --timeout=120s
done
$K -n external-secrets rollout status deploy/external-secrets-webhook --timeout=300s

echo "== stage 2: platform config"
$K apply -f "$work/02-config.yaml"

echo "== stage 3: app"
/usr/local/bin/ecr-pull-secret
$K apply -f "$work/03-app.yaml"
$K -n "$NS" wait --for=condition=Ready "externalsecret/$APP-secrets" --timeout=180s
if ! $K -n "$NS" rollout status "deploy/$APP" --timeout=300s; then
  echo "!! rollout did not become ready: rolling back"
  $K -n "$NS" rollout undo "deploy/$APP"
  $K -n "$NS" rollout status "deploy/$APP" --timeout=300s
  exit 1
fi
$K -n "$NS" rollout history "deploy/$APP" | tail -n 6
$K -n "$NS" get pods -o wide
