#!/usr/bin/env bash
# Signed URL evidence: upload an attachment, fetch a 5-minute presigned URL,
# download it (200), wait for expiry, try again (403). Bucket stays private.
. "$(dirname "$0")/lib.sh"
URL="${APP_URL:-$(tf_out app_url)}"; TTL="${TTL:-300}"
id=$(curl -sk -X POST "$URL/api/items" -H 'content-type: application/json' -d '{"title":"VPN broken","description":"see screenshot"}' | jq -r .id)
echo "screenshot of the error" > /tmp/attachment.txt
curl -sk -F "file=@/tmp/attachment.txt" "$URL/api/items/$id/attachment" | jq -c .
signed=$(curl -sk "$URL/api/items/$id/attachment-url?ttl=$TTL" | jq -r .url)
echo "signed URL: ${signed%%\?*}?X-Amz-...(truncated)"
echo "direct object URL without signature -> $(curl -s -o /dev/null -w '%{http_code}' "${signed%%\?*}") (expect 403)"
echo "signed URL now                       -> $(curl -s -o /dev/null -w '%{http_code}' "$signed") (expect 200)"
log "waiting $((TTL + 5)) s for expiry"; sleep $((TTL + 5))
echo "signed URL after expiry              -> $(curl -s -o /dev/null -w '%{http_code}' "$signed") (expect 403)"
