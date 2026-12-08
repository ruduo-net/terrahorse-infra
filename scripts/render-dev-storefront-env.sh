#!/bin/sh
set -eu

region=eu-north-1
prefix=/terrahorse/dev/ec2
runtime_dir=/run/terrahorse-dev-storefront

case "$(aws sts get-caller-identity --region "$region" --query Arn --output text)" in
  arn:aws:sts::462432303731:assumed-role/terrahorse-ec2-dev/i-*) ;;
  *) echo 'Run on the TerraHorse dev EC2 host with its instance role.' >&2; exit 1 ;;
esac
test "$(id -u)" -eq 0
test ! -L "$runtime_dir"

umask 077
install -d -o root -g docker -m 0750 "$runtime_dir"
scratch=$(mktemp -d "$runtime_dir/.render.XXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

aws ssm get-parameter --region "$region" --name "$prefix/config" \
  --query Parameter.Value --output text > "$scratch/config.json"

set -- SALEOR_COMMERCE_APP_TOKEN COMMERCE_EVENT_HMAC_KEY MONTONIO_ACCESS_KEY MONTONIO_SECRET_KEY EMAIL_URL
secrets=$(printf '%s\n' "$@" | jq -Rsc 'split("\n")[:-1]')
for name in "$@"; do
  shift
  set -- "$@" "$prefix/$name"
done
aws ssm get-parameters --region "$region" --with-decryption --names "$@" --output json > "$scratch/secrets.json"

jq -er --argjson secrets "$secrets" --slurpfile parameters "$scratch/secrets.json" '
  def entry($key; $value):
    if ($value | type) == "string" and ($value | length) > 0 and
      ($value | explode | any(. == 0 or . == 10 or . == 13) | not)
    then "\($key)=\($value)" else error("invalid storefront setting: \($key)") end;
  if .NUXT_PUBLIC_SITE_URL != "https://dev.terrahorse.lt" or
     .PAYMENT_CALLBACK_ORIGIN != "https://dev.terrahorse.lt" or
     .SALEOR_API_URL != "https://api:8443/graphql/" or
     .MONTONIO_PAYMENTS_API_URL != "https://sandbox-stargate.montonio.com/api" or
     .MONTONIO_SHIPPING_API_URL != "https://sandbox-shipping.montonio.com"
  then error("unexpected dev storefront endpoints") else . end |
  . as $config |
  ($parameters[0] | .InvalidParameters as $invalid |
    if $invalid == [] then .Parameters else error("missing storefront secrets") end |
    map({key: (.Name | split("/") | last), value: .Value}) | from_entries
  ) as $credentials |
  (["NUXT_PUBLIC_SITE_URL", "NUXT_PUBLIC_I18N_BASE_URL", "NUXT_PUBLIC_PRODUCT_EDITOR_URL",
   "SALEOR_API_URL", "SALEOR_CHANNEL", "INVOICE_S3_BUCKET", "SALEOR_STOCK_AVAILABILITY_MODE",
   "SALEOR_STOCK_COUNTRY_CODE", "SALEOR_PAYMENT_GATEWAY_ID", "SALEOR_PAYMENT_APP_ID",
   "PAYMENT_CALLBACK_ORIGIN", "MONTONIO_SHIPPING_API_URL", "MONTONIO_PAYMENTS_API_URL",
   "SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID", "SALEOR_VENIPAK_COURIER_METHOD_ID",
   "DEFAULT_FROM_EMAIL", "EMAIL_FROM_NAME", "LOG_LEVEL"][] as $key |
   entry($key; $config[$key])),
  ($secrets[] as $key | entry($key; $credentials[$key]))
' "$scratch/config.json" > "$scratch/web.env"

chgrp docker "$scratch/web.env"
chmod 0640 "$scratch/web.env"
mv -f -- "$scratch/web.env" "$runtime_dir/web.env"
