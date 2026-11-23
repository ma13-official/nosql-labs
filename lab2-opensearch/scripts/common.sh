#!/usr/bin/env bash
# common.sh — общие функции для лабораторной №2 (OpenSearch)

set -euo pipefail

die() { echo "❌ $*" >&2; exit 1; }

# Wait for OpenSearch to be ready
wait_opensearch() {
  local max_wait=${1:-60}
  local waited=0
  while [[ $waited -lt $max_wait ]]; do
    if curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/_cluster/health?status=yellow" | grep -q '"status"'; then
      echo "✅ OpenSearch ready"
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  die "OpenSearch not ready after ${max_wait}s"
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