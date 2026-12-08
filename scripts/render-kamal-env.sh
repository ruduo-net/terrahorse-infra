#!/bin/bash
set -euo pipefail

settings=${1:?settings file}
service=${2:?app roles or accessory name}
region=$(jq -er '.region' "$settings")
prefix=$(jq -er '.parameter_prefix' "$settings")
runtime_dir=/run/terrahorse-kamal
umask 077
scratch=$(mktemp -d "$runtime_dir/.render.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

render() {
  local name=$1
  shift
  local keys=()
  for key in "$@"; do keys+=("$prefix/$key"); done
  aws ssm get-parameters --region "$region" --names "${keys[@]}" --with-decryption \
    --output json > "$scratch/secrets"
  jq -er --slurpfile response "$scratch/secrets" \
    --arg service "$name" -f /etc/terrahorse/kamal/runtime-env.jq "$scratch/config" > "$scratch/env"
  mv -f "$scratch/env" "$runtime_dir/$name.env"
}

case "$service" in
  all|apps|db|saleor-api|saleor-worker|dashboard|tunnel)
    aws ssm get-parameter --region "$region" --name "$prefix/config" \
      --query Parameter.Value --output text > "$scratch/config"
    ;;
esac
if [[ "$service" = all || "$service" = apps ]]; then
  /usr/local/sbin/terrahorse-render-storefront-env "$settings"
  editor=$(jq -r '.editor_host // empty' "$settings")
  if [[ -n "$editor" ]]; then
    render editor OPENAI_API_KEY EDITOR_GITHUB_TOKEN
  fi
  if jq -e '.shipment_enabled' "$settings" >/dev/null; then
    render shipment SALEOR_COMMERCE_APP_TOKEN MONTONIO_ACCESS_KEY MONTONIO_SECRET_KEY SALEOR_SHIPMENT_PAGE_TYPE_ID
  fi
fi
if [[ "$service" = all || "$service" = db ]]; then
  render db POSTGRES_PASSWORD
fi
if [[ "$service" = all || "$service" = saleor-api || "$service" = saleor-worker ]]; then
  render saleor POSTGRES_PASSWORD SECRET_KEY EMAIL_URL
fi
if [[ "$service" = all || "$service" = dashboard ]]; then
  jq -er --arg service dashboard --slurpfile response /dev/null \
    -f /etc/terrahorse/kamal/runtime-env.jq "$scratch/config" > "$scratch/env"
  mv -f "$scratch/env" "$runtime_dir/dashboard.env"
fi
if [[ "$service" = all || "$service" = tunnel ]]; then
  render tunnel CLOUDFLARED_TUNNEL_TOKEN
fi
