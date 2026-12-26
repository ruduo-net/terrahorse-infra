def valid_value:
  type == "string" and length > 0 and (explode | all(. != 0 and . != 10 and . != 13));
def env:
  to_entries[] | .key as $key | .value |
  if valid_value
  then "\($key)=\(.)"
  else error("invalid configuration for \($key)") end;
def require_keys($keys):
  . as $values | reduce $keys[] as $key ({}; .[$key] = $values[$key]);
def common_role:
  require_keys(["NUXT_PUBLIC_SALEOR_API_URL", "SALEOR_DASHBOARD_URL", "LOG_LEVEL"]);
def private_api($url):
  if $url == "https://api:8443/graphql/" then $url else error("invalid private Saleor endpoint") end;

def montonio_keys:
  ["MONTONIO_MODE", "MONTONIO_PAYMENTS_API_URL", "MONTONIO_SHIPPING_API_URL"];
def check_endpoints($settings):
  . as $config |
  if any(montonio_keys[]; $settings.endpoints[.] | valid_value | not)
     or any($settings.endpoints | to_entries[]; $config[.key] != .value)
  then error("unexpected storefront endpoints") else . end;

def storefront($settings; $secrets):
  require_keys(["NUXT_PUBLIC_SITE_URL", "NUXT_PUBLIC_I18N_BASE_URL",
    "SALEOR_API_URL", "SALEOR_CHANNEL", "SALEOR_STOCK_AVAILABILITY_MODE",
    "SALEOR_STOCK_COUNTRY_CODE", "SALEOR_PAYMENT_GATEWAY_ID", "SALEOR_PAYMENT_APP_ID",
    "PAYMENT_CALLBACK_ORIGIN",
    "SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID", "SALEOR_VENIPAK_COURIER_METHOD_ID",
    "DEFAULT_FROM_EMAIL", "EMAIL_FROM_NAME", "LOG_LEVEL"] + montonio_keys + $settings.extra_env_keys) +
  ($secrets | require_keys($ARGS.positional)) +
  (if $settings | has("account_redis_url") then
    if ($secrets.ACCOUNT_HMAC_KEY | length) < 32 then error("invalid account key") else
      {ACCOUNT_REDIS_URL: $settings.account_redis_url, CUSTOMER_ACCOUNTS_ENABLED: "true"}
    end
  else {} end);

(if $service == "web" or $service == "shipment" then check_endpoints($ARGS.named.settings[0])
 else . end) as $config |
($response[0] // {}) |
if $service != "dashboard" and .InvalidParameters != []
then error("missing runtime parameters") else . end |
[.Parameters[]? | {key: (.Name | split("/") | last), value: .Value}] | from_entries as $secrets |
# Check requested keys before interpolation can turn a missing value into text.
if any($ARGS.positional[]; $secrets[.] | valid_value | not)
then error("invalid runtime parameter") else . end |
(if $service == "web" then
  $config | storefront($ARGS.named.settings[0]; $secrets)
elif $service == "db" then
  { POSTGRES_USER: "saleor", POSTGRES_DB: "saleor" } + ($secrets | require_keys(["POSTGRES_PASSWORD"]))
elif $service == "saleor" then
  ($secrets | require_keys(["SECRET_KEY", "EMAIL_URL"])) +
  ($config | require_keys(["DEFAULT_FROM_EMAIL"])) + {
    ALLOWED_HOSTS: $config.SALEOR_ALLOWED_HOSTS,
    ALLOWED_CLIENT_HOSTS: $config.SALEOR_ALLOWED_CLIENT_HOSTS,
    PUBLIC_URL: $config.SALEOR_PUBLIC_URL,
    DASHBOARD_URL: $config.SALEOR_DASHBOARD_URL,
    STOREFRONT_URL: $config.NUXT_PUBLIC_SITE_URL,
    DATABASE_URL: "postgres://saleor:\($secrets.POSTGRES_PASSWORD | @uri)@db:5432/saleor",
    CACHE_URL: "redis://cache:6379/0",
    CELERY_BROKER_URL: "redis://cache:6379/1",
    DEBUG: "False"
  }
elif $service == "dashboard" then
  { API_URL: $config.SALEOR_DASHBOARD_API_URL }
elif $service == "tunnel" then
  { TUNNEL_TOKEN: $secrets.CLOUDFLARED_TUNNEL_TOKEN }
elif $service == "editor" then
  ($config | common_role + require_keys([
    "NUXT_PUBLIC_PRODUCT_EDITOR_URL", "NUXT_PUBLIC_PRODUCT_EDITOR_STOREFRONT_URL",
    "SALEOR_PUBLIC_URL", "OPENAI_PRODUCT_EDITOR_MODEL", "EDITOR_GITHUB_REPOSITORY", "EDITOR_CODEX_LOGIN"
  ])) + ($secrets | require_keys(["OPENAI_API_KEY", "EDITOR_GITHUB_TOKEN"])) + {
    NUXT_PUBLIC_SITE_URL: $config.NUXT_PUBLIC_PRODUCT_EDITOR_URL,
    NUXT_PUBLIC_I18N_BASE_URL: $config.NUXT_PUBLIC_PRODUCT_EDITOR_URL,
    SALEOR_API_URL: private_api($config.SALEOR_EDITOR_API_URL),
    PRODUCT_EDITOR_REDIS_URL: "redis://cache:6379/2"
  }
elif $service == "shipment" then
  ($config | common_role + require_keys([
    "SALEOR_CHANNEL", "SALEOR_VENIPAK_PARCEL_LOCKER_METHOD_ID", "SALEOR_VENIPAK_COURIER_METHOD_ID",
    "MONTONIO_MODE"
  ])) + ($secrets | require_keys([
    "SALEOR_COMMERCE_APP_TOKEN", "MONTONIO_ACCESS_KEY", "MONTONIO_SECRET_KEY", "SALEOR_SHIPMENT_PAGE_TYPE_ID"
  ])) + {
    NUXT_PUBLIC_SITE_URL: $config.SHIPMENT_OPERATOR_PUBLIC_URL,
    NUXT_PUBLIC_I18N_BASE_URL: $config.SHIPMENT_OPERATOR_PUBLIC_URL,
    NUXT_APP_CDN_URL: "\($config.SHIPMENT_OPERATOR_PUBLIC_URL)/shipment-operator/assets",
    SALEOR_API_URL: private_api($config.SALEOR_OPERATOR_API_URL),
    SHIPMENT_OPERATOR_REDIS_URL: "redis://cache:6379/2",
    MONTONIO_SHIPPING_API_URL: "\($config.MONTONIO_SHIPPING_API_URL)/api/v2"
  } + (if $config | has("MONTONIO_SHIPPING_STORE_ID") then
    $config.MONTONIO_SHIPPING_STORE_ID as $id |
    if ($id | type == "string" and test("^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"))
    then {MONTONIO_SHIPPING_STORE_ID: $id}
    else error("invalid Montonio shipping store ID") end
  else {} end)
else error("unknown runtime service: \($service)") end) | env
