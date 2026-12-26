#!/bin/bash
set -euo pipefail

settings=/etc/terrahorse/kamal/storefront.json
version=${1:?expected a release version, --recover or --check-recovery [rollback-version]}
fail() { printf 'TerraHorse release: %s\n' "$1" >&2; exit 1; }

release_tag() {
  [[ $1 =~ ^release-[a-f0-9]{7}-[0-9]+$ ]] || fail 'invalid release version'
  printf '%s-%s\n' "$tag_prefix" "${1#release-}"
}

check_image() {
  local tag=$1 digest
  digest=$(aws ecr batch-get-image --region "$region" --registry-id "${registry%%.*}" \
    --repository-name "$repository" --image-ids "imageTag=$tag" \
    --query 'images[0].imageId.imageDigest' --output text) || fail "cannot query ECR for $tag"
  # ECR also reports missing images in a successful response's failures list.
  [[ $digest =~ ^sha256:[a-f0-9]{64}$ ]] || fail "no image available for $tag"
  printf 'Available in ECR %s:%s (%s)\n' "$repository" "$tag" "$digest"
}

[[ $# == 1 || ( $1 == --check-recovery && $# == 2 ) ]] || fail 'unexpected release arguments'

# Serialize recovery with CI through verification and the atomic release update.
exec 8>/run/terrahorse-release.lock
flock -w 60 8 || fail 'another release is in progress'
mountpoint -q /opt/terrahorse/data || fail 'data volume is not mounted'
service=$(jq -er '.service' "$settings")
tag_prefix=$(jq -er '.tag_prefix' "$settings")
record="/opt/terrahorse/data/$service.release"
recover=false
if [[ $version == --recover || $version == --check-recovery ]]; then
  recover=true
  if [[ -e "$record" ]]; then
    version=$(cat "$record")
  else
    version=$(jq -r '.recovery_seed // empty' "$settings")
    if [[ -z "$version" ]]; then
      [[ $1 == --recover ]] || fail 'no release recorded for recovery'
      echo 'No release recorded. Waiting for first activation.'
      exit 0
    fi
  fi
fi
tag=$(release_tag "$version")
host=$(jq -er '.host' "$settings")
editor=$(jq -r '.editor_host // empty' "$settings")

if "$recover"; then
  region=$(jq -er '.region' "$settings")
  registry=$(jq -er '.registry' "$settings")
  repository=$(jq -er '.repository' "$settings")
  check_image "$tag"
  if [[ $1 == --check-recovery ]]; then
    if [[ $# == 2 ]]; then
      [[ $2 != "$version" ]] || fail 'rollback must be a different release'
      rollback_tag=$(release_tag "$2")
      check_image "$rollback_tag"
    fi
    exit 0
  fi

  source /usr/local/lib/terrahorse/recovery.sh
  recover_services
fi

verify_health() {
  local host=$1 port=$2 service=$3 response
  response=$(curl -fsS --max-time 10 -H "Host: $host" "http://127.0.0.1:$port/health") ||
    fail "$service origin health check failed"
  jq -e --arg version "$version" --arg service "$service" \
    '.status == "ok" and .service == $service and .version == $version' \
    <<<"$response" >/dev/null || fail "Kamal did not activate $service at $version"
}

verify_release() {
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
}

# A retry after a tunnel failure should leave healthy app containers in place.
if ! "$recover" || ! (verify_release) 2>/dev/null; then
  /usr/local/bin/kamal deploy --skip-push --version "$tag"
  verify_release
fi

if "$recover"; then
  boot_accessory tunnel
  wait_for "public storefront at $version" public_ready
fi

pending=$(mktemp "$record.XXXXXX")
trap 'rm -f -- "$pending"' EXIT
printf '%s\n' "$version" > "$pending"
mv -fT -- "$pending" "$record"
printf 'Verified TerraHorse release %s\n' "$version"
