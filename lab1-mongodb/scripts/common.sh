#!/usr/bin/env bash
# common.sh — общие функции для лабораторной №1 (MongoDB)

set -euo pipefail

die() { echo "❌ $*" >&2; exit 1; }

# Wait for MongoDB to be ready
wait_mongo() {
  local max_wait=${1:-30}
  local waited=0
  while [[ $waited -lt $max_wait ]]; do
    if mongosh --eval "db.runCommand({ping:1})" "admin" -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin 2>/dev/null; then
      echo "✅ MongoDB ready"
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  die "MongoDB not ready after ${max_wait}s"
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