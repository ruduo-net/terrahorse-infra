#!/bin/bash
# Sourced by terrahorse-deploy during first boot, under the release lock.

wait_for() {
  local name=$1 deadline=$((SECONDS + 180))
  shift
  until "$@" >/dev/null 2>&1; do
    (( SECONDS < deadline )) || fail "timed out waiting for $name"
    sleep 3
  done
}

boot_accessory() {
  local container="$service-$1"
  case "$(docker inspect --type container -f '{{.State.Status}}' "$container" 2>/dev/null || true)" in
    running) return ;;
    created|exited) docker start "$container" ;;
    '') /usr/local/bin/kamal accessory boot "$1" ;;
    *) fail "unexpected container state for $container" ;;
  esac
}

cache_ready() {
  docker exec "$service-cache" valkey-cli ping | grep -qx PONG
}

saleor_ready() {
  curl -fsS --max-time 5 --cacert /opt/terrahorse/data/tls/api.crt \
    --resolve api:8443:127.0.0.1 -H 'Content-Type: application/json' \
    --data '{"query":"{ shop { name } }"}' https://api:8443/graphql/ |
    jq -e '.data.shop.name and (.errors | not)'
}

invoice_ready() {
  jq -e '(.Expiration | sub("\\+00:00$"; "Z") | sub("\\.[0-9]+Z$"; "Z") |
    fromdateiso8601) > (now + 60)' /run/terrahorse-invoice/credentials.json
}

recover_services() {
  local name
  # Only a restored cluster may be used for recovery. Alpine indexes use different collation rules.
  [[ $(cat /opt/terrahorse/data/postgres/19/chainguard/PG_VERSION) == 19 ]] ||
    fail 'expected a restored PostgreSQL 19 cluster in postgres/19/chainguard'
  boot_accessory db
  wait_for PostgreSQL docker exec "$service-db" pg_isready -U saleor -d saleor
  boot_accessory cache
  wait_for Valkey cache_ready
  boot_accessory saleor-api
  docker exec "$service-saleor-api" python3 manage.py migrate --noinput
  wait_for Saleor saleor_ready
  boot_accessory saleor-worker
  boot_accessory dashboard
  wait_for Dashboard curl -fsS --max-time 5 http://127.0.0.1:9000/
  boot_accessory origins
  for name in saleor-worker origins; do
    [[ $(docker inspect -f '{{.State.Status}}' "$service-$name") == running ]] ||
      fail "$name is not running"
  done
  if jq -e '.extra_env_keys | index("INVOICE_S3_BUCKET")' "$settings" >/dev/null; then
    wait_for 'invoice credentials' invoice_ready
  fi
}

public_ready() {
  curl -fsS --max-time 8 "https://$host/health" |
    jq -e --arg version "$version" \
      '.status == "ok" and .service == "storefront" and .version == $version'
}
