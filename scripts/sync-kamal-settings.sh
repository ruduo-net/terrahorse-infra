#!/bin/bash
set -euo pipefail

config_dir=/etc/terrahorse/kamal
source_file="$config_dir/settings-source.json"
settings="$config_dir/storefront.json"
fail() { printf 'TerraHorse settings: %s\n' "$1" >&2; exit 1; }

[[ $# -eq 0 ]] || fail 'unexpected arguments'
umask 077
exec 9>"$config_dir/.storefront-settings.lock"
flock -w 60 9 || fail 'another settings update is running'

region=$(jq -er '.region' "$source_file")
environment=$(jq -er '.environment' "$source_file")
role=$(jq -er '.role_prefix' "$source_file")
parameter=$(jq -er '.parameter_name' "$source_file")
[[ "$environment" =~ ^[a-z][a-z0-9-]*$ && "$region" =~ ^[a-z0-9-]+$ &&
   "$parameter" = "/terrahorse/$environment/kamal/storefront-settings" &&
   "$role" =~ ^arn:aws:sts::([0-9]{12}):assumed-role/terrahorse-ec2-"$environment"/$ ]] ||
  fail 'invalid host settings source'
account=${BASH_REMATCH[1]}
caller=$(aws sts get-caller-identity --region "$region" --query Arn --output text)
[[ "$caller" = "$role"i-* ]] || fail 'unexpected EC2 instance role'

staged=$(mktemp "$config_dir/.storefront.json.XXXXXX")
trap 'rm -f -- "$staged"' EXIT
trap 'exit 1' HUP INT TERM
aws ssm get-parameter --region "$region" --name "$parameter" --output json |
  jq -ceS --arg parameter "$parameter" --arg region "$region" --arg env "$environment" \
    --arg role "$role" --arg registry "$account.dkr.ecr.$region.amazonaws.com" '
    def hostname: type == "string" and length > 0 and length <= 253 and
      (split(".") | all(.[]; test("^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\z")));
    def https_url: type == "string" and
      test("^https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?(/[^[:space:]?#]*)?\\z") and
      (split("/")[2] | split(":") | (.[0] | hostname) and
       ((.[1] // "443" | tonumber) as $port | $port > 0 and $port <= 65535)) and
      (explode | all(. >= 32 and . != 127));
    .Parameter | select(.Name == $parameter and .Type == "String") | .Value | fromjson |
    select(
      keys == ["editor_host","endpoints","env_file","extra_env_keys","host","log_group",
               "parameter_prefix","region","registry","repository","role_prefix",
               "runtime_environment","service","shipment_enabled","tag_prefix"] and
      .region == $region and .role_prefix == $role and .registry == $registry and
      .service == "terrahorse-\($env)-storefront" and .tag_prefix == "\($env)-storefront" and
      .log_group == "/terrahorse/\($env)/storefront" and .parameter_prefix == "/terrahorse/\($env)/ec2" and
      .env_file == "/run/terrahorse-storefront/web.env" and
      (.repository | type == "string" and test("^[a-z0-9]+([._/-][a-z0-9]+)*\\z")) and
      (.host | hostname) and (.editor_host == null or (.editor_host | hostname)) and
      (.runtime_environment | type == "string" and test("^[a-zA-Z0-9_-]+\\z")) and
      (.shipment_enabled | type == "boolean") and
      (.endpoints | keys == ["MONTONIO_PAYMENTS_API_URL","MONTONIO_SHIPPING_API_URL",
                             "NUXT_PUBLIC_SITE_URL","PAYMENT_CALLBACK_ORIGIN","SALEOR_API_URL"]
                  and all(.[]; https_url)) and
      (.extra_env_keys | type == "array" and length == (unique | length) and
       all(.[]; type == "string" and test("^(NUXT_PUBLIC_[A-Z0-9_]+|SALEOR_DASHBOARD_URL|INVOICE_S3_BUCKET)\\z")))
    )
  ' > "$staged" 2>/dev/null || fail 'unable to read valid public storefront settings'

# Cloud-init may serialize the same JSON with different whitespace.
if [[ -f "$settings" && ! -L "$settings" && $(stat -c '%u:%g:%a' "$settings") = '0:0:644' ]] &&
   jq -se --slurpfile next "$staged" '. == $next' "$settings" >/dev/null 2>&1; then
  exit 0
fi
chown root:root "$staged"
chmod 0644 "$staged"
mv -fT -- "$staged" "$settings"
