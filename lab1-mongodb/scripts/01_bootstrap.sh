#!/usr/bin/env bash
# 01_bootstrap.sh — установка MongoDB и подготовка окружения

set -euo pipefail

export_env

section "Обновление системных пакетов"
apt-get update && apt-get install -y wget gnupg2 curl jq 2>&1 | tail -3

section "Импорт ключа MongoDB"
wget -qO - https://www.mongodb.org/static/pgkeys.org.key | apt-key add - 2>/dev/null || \
  curl -fsSL https://www.mongodb.org/static/pgkeys.org.key | gpg --dearmor | tee /usr/share/keyrings/mongodb.gpg > /dev/null

section "Добавление репозитория MongoDB"
echo "deb [ arch=arm64 signed-by=/usr/share/keyrings/mongodb.gpg ] https://repo.mongodb.org/apt/ubuntu jammy/mongodb-org/${MONGO_VERSION}/multiverse" | tee /etc/apt/sources.list.d/mongodb-org.list

section "Установка MongoDB"
apt-get update && apt-get install -y mongodb-org="${MONGO_VERSION}*" 2>&1 | tail -5

section "Создание директорий"
mkdir -p "$MONGO_DATA_DIR" "$MONGO_LOG_DIR"
chown -R "$(whoami)" "$MONGO_DATA_DIR" "$MONGO_LOG_DIR"

section "Создание systemd юнита"
cat > /etc/systemd/system/mongod.service <<'EOF'
[Unit]
Description=MongoDB Database Server
After=network.target

[Service]
User=$(whoami)
ExecStart=/usr/bin/mongod --config /etc/mongod.conf
Restart=on-failure
LimitNOFILE=64000

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload

section "Запуск MongoDB"
mongod --config /etc/mongod.conf &>/var/log/mongodb/mongod.log &
wait_mongo 45

section "Создание административного пользователя"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("admin");
  db.createUser({
    user: "root",
    pwd: "${MONGO_ROOT_PASSWORD}",
    roles: [{ role: "userAdminAnyDatabase", db: "admin" },
            { role: "dbAdminAnyDatabase", db: "admin" }]
  });
'

echo "✅ Bootstrap complete — MongoDB running on port 27017"