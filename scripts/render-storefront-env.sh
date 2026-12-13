#!/bin/sh
set -eu

settings=${1:?expected the storefront settings path}
region=$(jq -er '.region' "$settings")
prefix=$(jq -er '.parameter_prefix' "$settings")
role_prefix=$(jq -er '.role_prefix' "$settings")
env_file=$(jq -er '.env_file' "$settings")
runtime_dir=$(dirname "$env_file")

test "$(id -u)" -eq 0
case "$(aws sts get-caller-identity --region "$region" --query Arn --output text)" in
  "$role_prefix"i-*) ;;
  *) echo 'Run on the EC2 host whose instance role matches the configured storefront.' >&2; exit 1 ;;
esac
test ! -L "$runtime_dir"

umask 077
install -d -o root -g docker -m 0750 "$runtime_dir"
scratch=$(mktemp -d "$runtime_dir/.render.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

aws ssm get-parameter --region "$region" --name "$prefix/config" \
  --query Parameter.Value --output text > "$scratch/config.json"

set -- SALEOR_COMMERCE_APP_TOKEN COMMERCE_EVENT_HMAC_KEY MONTONIO_ACCESS_KEY MONTONIO_SECRET_KEY EMAIL_URL
if jq -e 'has("account_redis_url")' "$settings" >/dev/null; then
  set -- "$@" SALEOR_ACCOUNT_APP_TOKEN ACCOUNT_HMAC_KEY
fi
secrets=$(printf '%s\n' "$@" | jq -Rsc 'split("\n")[:-1]')
for name in "$@"; do
  shift
  set -- "$@" "$prefix/$name"
done
aws ssm get-parameters --region "$region" --with-decryption --names "$@" --output json > "$scratch/secrets.json"

jq -er --argjson secrets "$secrets" --slurpfile parameters "$scratch/secrets.json" \
  --slurpfile settings "$settings" '
  def entry($key; $value):
    if ($value | type) == "string" and ($value | length) > 0 and
      ($value | explode | any(. == 0 or . == 10 or . == 13) | not)
    then "\($key)=\($value)" else error("invalid storefront setting: \($key)") end;
  . as $config |
  if any($settings[0].endpoints | to_entries[]; $config[.key] != .value)
  then error("unexpected storefront endpoints") else . end |
  ($parameters[0] | .InvalidParameters as $invalid |
    if $invalid == [] then .Parameters else error("missing storefront secrets") end |
    map({key: (.Name | split("/") | last), value: .Value}) | from_entries
  ) as $credentials |
  ((["NUXT_PUBLIC_SITE_URL", "NUXT_PUBLIC_I18N_BASE_URL",
   "SALEOR_API_URL", "SALEOR_CHANNEL", "SALEOR_STOCK_AVAILABILITY_MODE",
   "SALEOR_STOCK_COUNTRY_CODE", "SALEOR_PAYMENT_GATEWAY_ID", "SALEOR_PAYMENT_APP_ID",
   "PAYMENT_CALLBACK_ORIGIN", "MONTONIO_SHIPPING_API_URL", "MONTONIO_PAYMENTS_API_URL",
   "SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID", "SALEOR_VENIPAK_COURIER_METHOD_ID",
   "DEFAULT_FROM_EMAIL", "EMAIL_FROM_NAME", "LOG_LEVEL"] + $settings[0].extra_env_keys)[] as $key |
   entry($key; $config[$key])),
  ($secrets[] as $key | entry($key; $credentials[$key])),
  (if $settings[0] | has("account_redis_url") then
    if ($credentials.ACCOUNT_HMAC_KEY | length) < 32 then error("invalid account key") else
      entry("ACCOUNT_REDIS_URL"; $settings[0].account_redis_url),
      entry("CUSTOMER_ACCOUNTS_ENABLED"; "true")
    end
  else empty end)
' "$scratch/config.json" > "$scratch/web.env"

chgrp docker "$scratch/web.env"
chmod 0640 "$scratch/web.env"
mv -f -- "$scratch/web.env" "$env_file"
