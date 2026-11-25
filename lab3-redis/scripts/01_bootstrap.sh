#!/usr/bin/env bash
# 01_bootstrap.sh — установка Redis и подготовка окружения

set -euo pipefail

export_env

section "Обновление системных пакетов"
apt-get update && apt-get install -y wget gcc make 2>&1 | tail -3

section "Скачивание и установка Redis"
cd /tmp
wget -q "${REDIS_DOWNLOAD_URL}" -O ${REDIS_TARBALL}
tar xzf ${REDIS_TARBALL}
cd redis-7.0.5
make 2>&1 | tail -5

section "Установка бинарника"
cp /tmp/redis-7.0.5/src/redis-server /usr/local/bin/redis-server
cp /tmp/redis-7.0.5/src/redis-cli /usr/local/bin/redis-cli

section "Создание директорий"
mkdir -p /var/lib/redis /var/log/redis
chown -R $(whoami):$(whoami) /var/lib/redis /var/log/redis

section "Создание конфига redis.conf"
cat > /etc/redis/redis.conf <<'REDCONF'
bind 0.0.0.0
port ${REDIS_PORT}
dir /var/lib/redis
logfile /var/log/redis/redis.log
requirepass ${REDIS_ADMIN_PASSWORD}
appendonly yes
appendfilename "appendonly.aof"
save ""
REDCONF

section "Запуск Redis"
redis-server /etc/redis/redis.conf &>/var/log/redis/redis-server.log &
wait_redis 30

section "Создание пользователя приложения"
redis-cli -a "${REDIS_ADMIN_PASSWORD}" ACL SETUSER "${REDIS_APP_PASSWORD}" ~* @all @all
redis-cli -a "${REDIS_ADMIN_PASSWORD}" ACL SETUSER default on > /dev/null

section "Настройка ключей по умолчанию"
for i in $(seq 1 ${REDIS_INITIAL_KEYS:-1000}); do
  key="shop:order:${i}"
  val="$(printf '%06d' $i)"
  redis-cli -a "${REDIS_ADMIN_PASSWORD}" SET "$key" "$val" > /dev/null
done

echo "✅ Bootstrap complete — Redis running on port ${REDIS_PORT}"