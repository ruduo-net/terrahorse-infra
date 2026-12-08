#!/bin/sh
set -eu

controller=ghcr.io/basecamp/kamal@sha256:933f25ffbf0af5c8da06cc0869ba744663aada96ec4deec214faf55c70f7d293
config_dir=/etc/terrahorse/kamal
work_dir=/var/lib/terrahorse-kamal
settings="$config_dir/storefront.json"
version=${1:?expected a release version}
fail() { printf 'Storefront deployment: %s\n' "$1" >&2; exit 1; }

jq -en --arg version "$version" '$version | test("\\Arelease-[a-f0-9]{7}-[0-9]+\\z")' >/dev/null ||
  fail 'invalid release version'
region=$(jq -er '.region' "$settings")
tag_prefix=$(jq -er '.tag_prefix' "$settings")
host=$(jq -er '.host' "$settings")
env_file=$(jq -er '.env_file' "$settings")
tag="$tag_prefix-${version#release-}"

# Read application settings and the short-lived ECR credential on the EC2 host.
/usr/local/sbin/terrahorse-render-storefront-env "$settings"
install -d -m 0700 "$work_dir" "$work_dir/.kamal"
KAMAL_REGISTRY_PASSWORD=$(aws ecr get-login-password --region "$region")
export KAMAL_REGISTRY_PASSWORD

# Use the host Docker daemon while keeping the Kamal process off the network.
docker run --rm --network none \
  --mount type=bind,src=/var/run/docker.sock,dst=/var/run/docker.sock \
  --mount "type=bind,src=$config_dir,dst=$config_dir,readonly" \
  --mount "type=bind,src=$work_dir,dst=$work_dir" \
  --mount "type=bind,src=$env_file,dst=$env_file,readonly" \
  --workdir "$work_dir" \
  -e "RUBYOPT=-r$config_dir/local.rb" -e "STOREFRONT_SETTINGS=$settings" \
  -e "STOREFRONT_RELEASE=$version" -e KAMAL_REGISTRY_PASSWORD \
  "$controller" deploy -c "$config_dir/storefront.yml" --skip-push --version "$tag"
unset KAMAL_REGISTRY_PASSWORD

health=$(curl -fsS --max-time 5 -H "Host: $host" http://127.0.0.1:3000/health) ||
  fail 'storefront health check failed'
printf '%s\n' "$health" |
  jq -e --arg version "$version" '.status == "ok" and .service == "storefront" and .version == $version' \
    >/dev/null || fail 'Kamal did not activate the selected storefront release'
