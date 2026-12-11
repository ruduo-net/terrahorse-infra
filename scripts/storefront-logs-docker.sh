#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || ! "$1" =~ ^(up|login|down|logs)$ ]]; then
  echo "Usage: $0 {up|login|down|logs}" >&2
  exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" == Darwin ]]; then
  cache_dir="$HOME/Library/Application Support/TerraHorse"
else
  cache_dir="$HOME/.local/share/terrahorse"
fi

export STOREFRONT_LOGS_DATA_DIR="${STOREFRONT_LOGS_DATA_DIR:-$cache_dir}"
export STOREFRONT_LOGS_UID="$(id -u)" STOREFRONT_LOGS_GID="$(id -g)"
compose=(docker compose --file "$repo_root/compose.storefront-logs.yml")

case "$1" in
  up)
    (umask 077; mkdir -p "$STOREFRONT_LOGS_DATA_DIR")
    "${compose[@]}" up --build --wait --wait-timeout 30
    echo "TerraHorse dashboard at http://127.0.0.1:${STOREFRONT_LOGS_PORT:-8765}/"
    ;;
  login)
    endpoint="$(docker context inspect --format '{{.Endpoints.docker.Host}}' "$(docker context show)")"
    if [[ "$endpoint" != unix:///* || "${DOCKER_HOST:-$endpoint}" != unix:///* ]]; then
      echo "Use a local Docker Engine to load an AWS session." >&2
      exit 1
    fi
    aws-vault exec lapkritinis-admin -- aws configure export-credentials --format process |
      "${compose[@]}" exec -T dashboard python install-session.py
    echo "AWS session loaded. Use Sync from CloudWatch in the dashboard."
    ;;
  down)
    "${compose[@]}" down
    ;;
  logs)
    "${compose[@]}" logs dashboard
    ;;
esac
