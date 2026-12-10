#!/bin/bash
set -euo pipefail

config_dir=/etc/terrahorse/kamal
work_dir=/var/lib/terrahorse-kamal
runtime_dir=/run/terrahorse-kamal
settings="$config_dir/storefront.json"
controller=ghcr.io/basecamp/kamal@sha256:933f25ffbf0af5c8da06cc0869ba744663aada96ec4deec214faf55c70f7d293

[ "$(id -u)" -eq 0 ] || { echo 'Run Kamal with sudo on the EC2 host.' >&2; exit 1; }
umask 077
install -d -m 0700 "$runtime_dir" "$work_dir/.kamal"
install -d -m 0750 /run/terrahorse-storefront

case "${1:-} ${2:-}" in
  deploy-release\ *|deploy\ *|redeploy\ *|setup\ *|rollback\ *|app\ boot|accessory\ boot|accessory\ reboot|accessory\ exec)
    mountpoint -q /opt/terrahorse/data || { echo 'TerraHorse data volume is not mounted.' >&2; exit 1; }
    exec 9>/run/terrahorse-deploy.lock
    flock -w 60 9 || { echo 'Another TerraHorse deployment is running.' >&2; exit 1; }
    if [[ "$1" = deploy-release && ( $# != 2 || ! ${2:-} =~ ^release-[a-f0-9]{7}-[0-9]+$ ) ]]; then
      echo 'Invalid storefront release version.' >&2; exit 1
    fi
    /usr/local/sbin/terrahorse-sync-kamal-settings
    if [[ "$1" = deploy-release ]]; then
      tag_prefix=$(jq -er '.tag_prefix' "$settings")
      set -- deploy --skip-push --version "$tag_prefix-${2#release-}"
    fi
    for network in terrahorse-backend terrahorse-operator; do
      docker network inspect "$network" >/dev/null 2>&1 || docker network create "$network" >/dev/null
    done
    case "${1:-}" in
      setup) render=all ;;
      accessory) render=${3:?Specify a Kamal accessory name} ;;
      *) render=apps ;;
    esac
    /usr/local/sbin/terrahorse-render-kamal-env "$settings" "$render"
    if [[ "$render" = saleor-api || "$render" = saleor-worker || "$render" = all ]]; then
      region=$(jq -er '.region' "$settings")
      prefix=$(jq -er '.parameter_prefix' "$settings")
      RSA_PRIVATE_KEY=$(aws ssm get-parameter --region "$region" --name "$prefix/RSA_PRIVATE_KEY" \
        --with-decryption --query Parameter.Value --output text)
      [[ "$RSA_PRIVATE_KEY" = '-----BEGIN '* ]] || { echo 'Invalid Saleor signing key.' >&2; exit 1; }
      export RSA_PRIVATE_KEY
    fi
    ;;
esac

region=$(jq -er '.region' "$settings")
export KAMAL_REGISTRY_PASSWORD
KAMAL_REGISTRY_PASSWORD=$(aws ecr get-login-password --region "$region")

exec docker run --rm --network none \
  --mount type=bind,src=/var/run/docker.sock,dst=/var/run/docker.sock \
  --mount "type=bind,src=$config_dir,dst=$config_dir,readonly" \
  --mount "type=bind,src=$work_dir,dst=$work_dir" \
  --mount "type=bind,src=$runtime_dir,dst=$runtime_dir,readonly" \
  --mount type=bind,src=/run/terrahorse-storefront,dst=/run/terrahorse-storefront,readonly \
  --workdir "$work_dir" \
  -e "RUBYOPT=-r$config_dir/local.rb" -e "STOREFRONT_SETTINGS=$settings" \
  -e KAMAL_REGISTRY_PASSWORD -e RSA_PRIVATE_KEY -e VERSION=host \
  "$controller" "$@" -c "$config_dir/storefront.yml"
