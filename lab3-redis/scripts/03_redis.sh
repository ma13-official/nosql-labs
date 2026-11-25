#!/usr/bin/env bash
# 03_redis.sh — advanced Redis operations and Sentinel

set -euo pipefail

export_env

section "1. Групповые операции"
print("MGET sample:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" MGET "product:1" "product:2" | head -5

section "2. Pipeline пример"
print("Pipeline SET + GET:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" --pipe <<'PIPE'
SET "pipeline:test" "value_from_pipeline"
GET "pipeline:test"
PIPE

section "3. Sentinel мониторинг"
print("Sentinel status:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" -p 26379 SENTINEL "mymaster" "status" 2>/dev/null | head -20 || echo "Sentinel not configured"

section "4. Failover симуляция"
print("Triggering failover (if Sentinel configured):")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" -p 26379 SENTINEL "mymaster" "failover" 2>/dev/null || echo "Failover not available"

section "5. Конфигурация кластера (без Sentinel)"
print("Redis info sample:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" INFO server | grep -E "redis_version|uptime|configured_clients"

section "6. Memory analysis"
print("Used memory:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" INFO memory | grep "used_memory_human"

section "7. Keyspace notifications"
redis-cli -a "${REDIS_ADMIN_PASSWORD}" CONFIG SET "notify-keyspace-events" "Ex" > /dev/null
print("Keyspace notifications enabled")

section "8. persistence check"
print("AOF status:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" CONFIG GET "appendonly" | tail -1

echo "✅ Redis lab 3 complete — advanced operations"