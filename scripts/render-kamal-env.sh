#!/bin/bash
set -euo pipefail

settings=${1:?settings file}
service=${2:?app roles or accessory name}
case "$service" in
  cache|origins) exit 0 ;; # No environment file.
  all|apps|db|saleor-api|saleor-worker|dashboard|tunnel) ;;
  *) echo 'Unknown Kamal service.' >&2; exit 1 ;;
esac

runtime_dir=/run/terrahorse-kamal
umask 077
scratch=$(mktemp -d "$runtime_dir/.render.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

# Keep host selections and the SSM configuration fixed for the entire render.
cp -- "$settings" "$scratch/settings"
settings="$scratch/settings"
region=$(jq -er '.region' "$settings")
prefix=$(jq -er '.parameter_prefix' "$settings")
if [[ "$service" = all || "$service" = apps ]]; then
  test "$(id -u)" -eq 0
  role_prefix=$(jq -er '.role_prefix' "$settings")
  case "$(aws sts get-caller-identity --region "$region" --query Arn --output text)" in
    "$role_prefix"i-*) ;;
    *) echo 'Run on the EC2 host whose instance role matches the configured storefront.' >&2; exit 1 ;;
  esac
  env_file=$(jq -er '.env_file' "$settings")
  web_dir=$(dirname "$env_file")
  test ! -L "$web_dir"
  install -d -o root -g docker -m 0750 "$web_dir"
fi

aws ssm get-parameter --region "$region" --name "$prefix/config" \
  --query Parameter.Value --output text |
  jq -es 'if length == 1 and (.[0] | type) == "object" then .[0]
          else error("expected one runtime configuration") end' > "$scratch/config"

render() {
  local name=$1 key
  shift
  if (( $# )); then
    local keys=()
    for key in "$@"; do keys+=("$prefix/$key"); done
    aws ssm get-parameters --region "$region" --names "${keys[@]}" --with-decryption \
      --output json > "$scratch/secrets"
  else
    : > "$scratch/secrets"
  fi
  # Pass only the requested key names as arguments. Values stay in the private file.
  jq -er --slurpfile response "$scratch/secrets" --slurpfile settings "$settings" \
    --arg service "$name" -f /etc/terrahorse/kamal/runtime-env.jq --args "$@" \
    < "$scratch/config" > "$scratch/$name.env"
}

if [[ "$service" = all || "$service" = apps ]]; then
  web_keys=(SALEOR_COMMERCE_APP_TOKEN COMMERCE_EVENT_HMAC_KEY MONTONIO_ACCESS_KEY MONTONIO_SECRET_KEY EMAIL_URL)
  if jq -e 'has("account_redis_url")' "$settings" >/dev/null; then
    web_keys+=(SALEOR_ACCOUNT_APP_TOKEN ACCOUNT_HMAC_KEY)
  fi
  render web "${web_keys[@]}"
  chgrp docker "$scratch/web.env"
  chmod 0640 "$scratch/web.env"
  if jq -e '.editor_host' "$settings" >/dev/null; then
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
  render dashboard
fi
if [[ "$service" = all || "$service" = tunnel ]]; then
  render tunnel CLOUDFLARED_TUNNEL_TOKEN
fi

# The Kamal wrapper holds the deployment lock. Publish only after every role passed.
for file in "$scratch"/*.env; do
  target="$runtime_dir/${file##*/}"
  if [[ "$file" = "$scratch/web.env" ]]; then target=$env_file; fi
  mv -f -- "$file" "$target"
done
