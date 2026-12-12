#!/bin/sh
set -eu
umask 077

# Finder may start Terminal without Homebrew's directories on PATH.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
scripts_dir="$(cd "$(dirname "$0")" && pwd)"
venv="$HOME/Library/Caches/TerraHorse/storefront-logs-venv"
duckdb_version=1.5.6

if [ ! -x "$venv/bin/python" ] || [ ! -x "$venv/bin/pip" ]; then
  if ! command -v python3.14 >/dev/null 2>&1; then
    echo "Install Python 3.14 with brew install python@3.14, then reopen the launcher." >&2
    exit 1
  fi
  python3.14 -m venv "$venv"
fi

if ! "$venv/bin/python" -c 'import sys, duckdb; sys.exit(duckdb.__version__ != sys.argv[1])' "$duckdb_version" 2>/dev/null; then
  "$venv/bin/python" -m pip --disable-pip-version-check install --only-binary=:all: "duckdb==$duckdb_version"
fi

exec "$venv/bin/python" -B "$scripts_dir/analyze-storefront-logs.py" --web "$@"
