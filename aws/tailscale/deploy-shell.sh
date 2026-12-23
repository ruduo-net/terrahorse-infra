#!/bin/bash -p
# Tailscale SSH passes the command as a single string. Never evaluate that string.
set -euo pipefail
export LC_ALL=C
[[ $# = 2 && $1 = -c ]] || exit 64
instance=$(cat /var/empty/th-deploy/instance)
if [[ "$2" = "probe $instance" ]]; then
  echo "Ready on $instance"
  exit 0
fi
[[ "$2" =~ ^deploy\ (i-[0-9a-f]{17})\ (release-[a-f0-9]{7}-[0-9]+)$ ]] || exit 64
[[ "${BASH_REMATCH[1]}" = "$instance" ]] || exit 64
release=${BASH_REMATCH[2]}

# Only stream known progress fields. Raw Docker arguments, stderr and container
# logs can contain credentials or GitHub Actions workflow commands.
progress() {
  local line verb='pull|login|run|start|stop|exec|rename|inspect|rm|network|ps|image|container'
  local start="Running docker ($verb)"
  local finish='Finished in [0-9.]+ seconds with exit status [0-9]+'
  local event="^ *INFO (\\[[a-f0-9]{8}\\] ($start|$finish)) "
  local health='^TerraHorse release: (storefront|product-editor|shipment-operator) origin health check failed$'
  while IFS= read -r line; do
    if [[ "$line" =~ $event ]]; then
      echo "${BASH_REMATCH[1]}"
    elif [[ "$line" =~ $health ]]; then
      echo "$line" >&2
    else
      case "$line" in
        "Pull app image..."|"Verified TerraHorse release $release") echo "$line" ;;
        "Another TerraHorse deployment is running."|"TerraHorse data volume is not mounted."|\
        "TerraHorse release: shipment page failed to load"|\
        "TerraHorse release: shipment page did not link its assets"|\
        "TerraHorse release: shipment asset origin could not serve the release"|\
        "TerraHorse release: shipment asset origin did not return JavaScript") echo "$line" >&2 ;;
      esac
    fi
  done
}

echo "Deploying $release on $instance"
/usr/bin/sudo -n /usr/local/sbin/terrahorse-deploy "$release" 2>&1 | progress || {
  status=$?
  echo "Deployment failed on $instance (exit $status)" >&2
  exit "$status"
}
