#!/usr/bin/env bash
# 01_bootstrap.sh — установка OpenSearch и подготовка окружения

set -euo pipefail

export_env

section "Обновление системных пакетов"
apt-get update && apt-get install -y wget gnupg2 curl jq 2>&1 | tail -3

section "Импорт ключа OpenSearch"
wget -qO - https://artifacts.elastic.co/GPG-KEY-opensearch | gpg --dearmor | tee /usr/share/keyrings/opensearch.gpg > /dev/null

section "Добавление репозитория"
echo "deb [ arch=arm64 signed-by=/usr/share/keyrings/opensearch.gpg ] https://artifacts.elastic.co/packages/opensearch/2.x/apt stable main" | tee /etc/apt/sources.list.d/opensearch.list

section "Установка OpenSearch"
apt-get update && apt-get install -y opensearch="${OPENSEARCH_VERSION}*" 2>&1 | tail -5

section "Настройка путей данных"
mkdir -p "$OPENSEARCH_DATA_DIR" "$OPENSEARCH_LOG_DIR"
chown -R opensearch:opensearch "$OPENSEARCH_DATA_DIR" "$OPENSEARCH_LOG_DIR"

section "Настройка opensearch.yml"
cat > /etc/opensearch/opensearch.yml <<'OPENSLY'
cluster.name: ${OPENSEARCH_CLUSTER_NAME}
node.name: ${OPENSEARCH_NODE_NAME}
path.data: ${OPENSEARCH_DATA_DIR}
path.logs: ${OPENSEARCH_LOG_DIR}
network.host: 0.0.0.0
http.port: ${OPENSEARCH_PORT_HTTP}
discovery.type: single-node
OPENSLY

section "Запуск OpenSearch"
/usr/share/opensearch/bin/opensearch &>/var/log/opensearch/opensearch.log &
wait_opensearch 60

section "Создание администратора"
# Wait and then create user via security admin
sleep 10
/usr/share/opensearch/bin/opensearch-security users create -u "${OPENSEARCH_ADMIN_USER}" -p "${OPENSEARCH_ADMIN_PASSWORD}" -r admin - DESC "Administrator user" 2>&1 | tail -3

echo "✅ Bootstrap complete — OpenSearch running on port ${OPENSEARCH_PORT_HTTP}"