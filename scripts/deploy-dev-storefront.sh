#!/bin/bash
set -euo pipefail

region=eu-north-1
registry=462432303731.dkr.ecr.eu-north-1.amazonaws.com
controller=ghcr.io/basecamp/kamal@sha256:933f25ffbf0af5c8da06cc0869ba744663aada96ec4deec214faf55c70f7d293
config_dir=/etc/terrahorse/kamal
version=${1:?expected a release version}
source_image=${2:?expected the source storefront image}
fail() { printf 'Dev storefront deployment: %s\n' "$1" >&2; exit 1; }

[[ "$version" =~ ^release-[a-f0-9]{7}-[0-9]+$ ]] || fail 'invalid release version'
[[ "$source_image" =~ ^462432303731\.dkr\.ecr\.eu-north-1\.amazonaws\.com/terrahorse@sha256:[a-f0-9]{64}$ ]] ||
  fail 'expected an immutable storefront digest'
tag="dev-storefront-${version#release-}"
image="$registry/terrahorse:$tag"

umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$scratch/docker" "$scratch/ssh"

# Validate the host role and keep application credentials on EC2.
"$config_dir/render-dev-storefront-env.sh"
aws ecr get-login-password --region "$region" > "$scratch/registry-password"
docker --config "$scratch/docker" login --username AWS --password-stdin "$registry" \
  < "$scratch/registry-password" >/dev/null
docker --config "$scratch/docker" pull --quiet "$image" >/dev/null
[[ "$(docker image inspect --format '{{index .Config.Labels "service"}} {{index .Config.Labels "lt.terrahorse.storefront.source-image"}}' "$image")" = "terrahorse-dev-storefront $source_image" ]] ||
  fail 'Kamal image does not match the selected release'

docker image inspect "$controller" >/dev/null 2>&1 || docker pull --quiet "$controller" >/dev/null
metadata=http://169.254.169.254/latest
token=$(curl -fsS --max-time 5 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' "$metadata/api/token")
instance=$(curl -fsS --max-time 5 -H "X-aws-ec2-metadata-token: $token" "$metadata/meta-data/instance-id")
[[ "$instance" =~ ^i-[a-f0-9]+$ ]] || fail 'invalid EC2 instance ID'
ssh-keygen -q -t ed25519 -N '' -f "$scratch/ssh/terrahorse-dev-storefront"
printf '127.0.0.1 ' > "$scratch/ssh/known_hosts"
cat /etc/ssh/ssh_host_ed25519_key.pub >> "$scratch/ssh/known_hosts"

# Register the key after fetching the images so it is still valid when Kamal connects.
[ "$(aws ec2-instance-connect send-ssh-public-key --region "$region" --instance-id "$instance" \
  --instance-os-user ec2-user --ssh-public-key "file://$scratch/ssh/terrahorse-dev-storefront.pub" \
  --query Success --output text)" = True ] || fail 'could not grant temporary loopback SSH access'

result=0
docker run --rm --network host --entrypoint sh \
  -v "$config_dir:/kamal:ro" -v "$scratch/ssh:/root/.ssh:ro" \
  -v "$scratch/registry-password:/run/ecr-password:ro" \
  -e "STOREFRONT_RELEASE=$version" -e STOREFRONT_SSH_HOST=127.0.0.1 -e STOREFRONT_SSH_PORT=22 \
  -w /kamal "$controller" -c '
    export KAMAL_REGISTRY_PASSWORD="$(cat /run/ecr-password)"
    exec kamal deploy -c dev-storefront.yml --skip-push --version "$1"
  ' sh "$tag" || result=$?

# Kamal can finish the traffic switch before a later cleanup step fails.
health=$(curl -fsS --max-time 5 -H 'Host: dev.terrahorse.lt' http://127.0.0.1:3000/health) ||
  fail 'Kamal storefront health check failed'
jq -e --arg version "$version" '.status == "ok" and .service == "storefront" and .version == $version' \
  <<< "$health" >/dev/null || fail 'Kamal did not activate the selected storefront release'
if [ "$result" -ne 0 ]; then
  printf 'Kamal exited with status %s after activating the verified release.\n' "$result" >&2
fi
