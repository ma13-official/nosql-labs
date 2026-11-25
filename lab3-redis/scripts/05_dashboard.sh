#!/usr/bin/env bash
# 05_dashboard.sh — provisioning Grafana дашборда для Redis

set -euo pipefail

export_env

section "Установка Grafana плагина для Redis"
# Устанавливаем официальный плагин Grafana для Redis
grafana-cli plugins install redis-datasource 2>&1 | tail -3

section "Создание конфига источника данных Redis"
mkdir -p /etc/grafana/provisioning/datasources

cat > /etc/grafana/provisioning/datasources/redis.yml <<'DATASOURCE_YML'
apiVersion: 1:
datasources:
  - name: Redis Lab 3
    type: redis-datasource
    access: proxy
    url: http://localhost:${REDIS_PORT}
    user: ""
    password: "${REDIS_APP_PASSWORD}"
    isDefault: true
    jsonData:
      database: 0
DATASOURCE_YML

section "Создание provisioning дашборда Redis"
mkdir -p /etc/grafana/provisioning/dashboards

cat > /etc/grafana/provisioning/dashboards/lab3-redis.json <<'DASHBOARD_YML'
apiVersion: 1:
providers:
  - name: 'default'
    folder: ''
    type: file
    allowUiUpdates: true
dashboards:
  title: 'Redis Lab 3 — Cache Analytics'
  uid: 'lab3-redis'
  panels:
    - type: 'stat'
      title: 'Total Keys'
      datasource: 'Redis Lab 3'
      targets:
        - target: 'db.size()'
          refId: 'A'
    - type: 'stat'
      title: 'Memory Usage'
      datasource: 'Redis Lab 3'
      targets:
        - target: 'db.memory()'
          refId: 'A'
    - type: 'graph'
      title: 'Key Pattern Counts'
      datasource: 'Redis Lab 3'
      targets:
        - target: 'db.keys("*")'
          refId: 'A'
DASHBOARD_YML

section "Перезапуск Grafana"
systemctl restart grafana-server 2>&1 | tail -3

echo "✅ Grafana dashboard provisioned for Redis"