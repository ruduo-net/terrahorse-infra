#!/bin/bash
set -euo pipefail

settings=/etc/terrahorse/kamal/storefront.json
version=${1:?expected a release version}
fail() { printf 'TerraHorse release: %s\n' "$1" >&2; exit 1; }

[[ "$version" =~ ^release-[a-f0-9]{7}-[0-9]+$ ]] || fail 'invalid release version'
tag_prefix=$(jq -er '.tag_prefix' "$settings")
host=$(jq -er '.host' "$settings")
editor=$(jq -r '.editor_host // empty' "$settings")

/usr/local/bin/kamal deploy --skip-push --version "$tag_prefix-${version#release-}"

verify_health() {
  local host=$1 port=$2 service=$3 response
  response=$(curl -fsS --max-time 10 -H "Host: $host" "http://127.0.0.1:$port/health") ||
    fail "$service origin health check failed"
  jq -e --arg version "$version" --arg service "$service" \
    '.status == "ok" and .service == $service and .version == $version' \
    <<<"$response" >/dev/null || fail "Kamal did not activate $service at $version"
}

verify_health "$host" 3000 storefront
if [[ -n "$editor" ]]; then
  verify_health "$editor" 3100 product-editor
fi
if jq -e '.shipment_enabled' "$settings" >/dev/null; then
  verify_health "$host" 3200 shipment-operator
  page=$(curl -fsS --max-time 10 -H "Host: $host" http://127.0.0.1:3200/en/shipment-operator) ||
    fail 'shipment page failed to load'
  asset=$(grep -oE '/shipment-operator/assets/_nuxt/([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.js' \
    <<<"$page" | sed -n '1p') || fail 'shipment page did not link its assets'
  asset_type=$(curl -fsS --max-time 10 -H "Host: $host" -o /dev/null -w '%{content_type}' \
    "http://127.0.0.1:3210$asset") || fail 'shipment asset origin could not serve the release'
  case "$asset_type" in
    application/javascript*|text/javascript*) ;;
    *) fail 'shipment asset origin did not return JavaScript' ;;
  esac
fi
printf 'Verified TerraHorse release %s\n' "$version"
