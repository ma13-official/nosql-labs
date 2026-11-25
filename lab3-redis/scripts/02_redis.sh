#!/usr/bin/env bash
# 02_redis.sh — настройка структур данных и пример операций

set -euo pipefail

export_env

section "1. Структуры данных: Hash (продукт)"
redis-cli -a "${REDIS_ADMIN_PASSWORD}" HSET "product:1" \
  "name" "Ноутбук" \
  "price" "45000" \
  "category" "electronics" \
  "stock" "10" > /dev/null
print("✅ Set product:1 fields")

section "2. Структуры данных: Set (категории)"
redis-cli -a "${REDIS_ADMIN_PASSWORD}" SADD "categories" "electronics" "clothing" "books" "home" > /dev/null
print("✅ Added categories to Set")

section "3. Структуры данных: List (история заказов)"
for i in 1 2 3 4 5; do
  redis-cli -a "${REDIS_ADMIN_PASSWORD}" LPUSH "orders:history" "ORDER-${i}" > /dev/null
done
print("✅ Pushed 5 orders to List")

section "4. Структуры данных: Sorted Set (рейтинг пользователей)"
for i in 1 2 3; do
  redis-cli -a "${REDIS_ADMIN_PASSWORD}" ZADD "users:ranking" ${i} "user:${i}" > /dev/null
done
print("✅ Added 3 users to Sorted Set")

section "5. Пример SET операций"
redis-cli -a "${REDIS_ADMIN_PASSWORD}" SADD "cart:user:1" "item:1" "item:2" "item:3" > /dev/null
redis-cli -a "${REDIS_ADMIN_PASSWORD}" SADD "cart:user:2" "item:2" "item:4" > /dev/null
print("✅ Created carts for users")

section "6. Пример GET с пагинацией"
print("First 10 orders:")
redis-cli -a "${REDIS_ADMIN_PASSWORD}" KEYS "shop:order:*" | head -10 | while read k; do
  val=$(redis-cli -a "${REDIS_ADMIN_PASSWORD}" GET "$k")
  echo "  $k = $val"
done

section "7. Пример COUNT и EXISTS"
print("Key shop:order:1 exists: $(redis-cli -a "${REDIS_ADMIN_PASSWORD}" EXISTS shop:order:1)")
print("Total order keys: $(redis-cli -a "${REDIS_ADMIN_PASSWORD}" DBSIZE)")

section "8. TTL пример"
redis-cli -a "${REDIS_ADMIN_PASSWORD}" SET "temp:key" "temporary_value" EX 3600 > /dev/null
print("TTL for temp:key: $(redis-cli -a "${REDIS_ADMIN_PASSWORD}" TTL temp:key) seconds")

echo "✅ Redis lab 2 complete — data structures configured"