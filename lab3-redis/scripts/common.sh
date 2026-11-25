#!/usr/bin/env bash
# common.sh — общие функции для лабораторной №3 (Redis)

set -euo pipefail

die() { echo "❌ $*" >&2; exit 1; }

# Wait for Redis to be ready
wait_redis() {
  local max_wait=${1:-30}
  local waited=0
  while [[ $waited -lt $max_wait ]]; do
    if redis-cli -a "$REDIS_ADMIN_PASSWORD" ping > /dev/null 2>&1; then
      echo "✅ Redis ready"
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  die "Redis not ready after ${max_wait}s"
}

# Print section header
section() { echo -e "\n=== $1 ==="; }

# Export variables from .env if present
export_env() {
  if [[ -f .env ]]; then
    set -a
    source .env
    set +a
  fi
}