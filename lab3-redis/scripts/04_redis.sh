#!/usr/bin/env bash
# 04_redis.sh — аналитика на основе Redis

set -euo pipefail

export_env

section "1. Топ ключей по объему"
print("Largest keys (memory):")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" MEMORY DOCTOR | grep "keys:" | head -5

section "2. Аналитика: распределение по категориям"
print("Categories distribution:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" SMEMBERS "categories" | while read cat; do
  count=$(redis-cli -a "${REDIS_ADMIN_PASSWORD}" SCARD "products_by_cat:${cat}")
  echo "  ${cat}: ${count} products"
done

section "3. Аналитика: активность заказов"
print("Recent orders (last 10):")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" LRANGE "orders:history" 0 9 | while read ord; do
  val=$(redis-cli -a "${REDIS_ADMIN_PASSWORD}" GET "$ord" 2>/dev/null || echo "no value")
  echo "  ${ord}: ${val}"
done

section "4. Аналитика: конверсия корзин"
print("Cart activity:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" EVAL "
local cart_key = KEYS[1]
local cart = redis.call('SMEMBERS', cart_key)
return #cart
" 1 "cart:user:1" | tr ' ' '\n' | sort | uniq -c | sort -rn | head -5
" 1 "cart:user:2"

section "5. Latency analysis"
print("Ping latency:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" PING | tr -d '\r'

section "6. Hit rate ( если включены Keyspace notifications)"
print("Keyspace notifications config:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" CONFIG GET "notify-keyspace-events"

echo "✅ Redis analytics complete"