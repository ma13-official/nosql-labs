#!/usr/bin/env bash
# 05_dashboard.sh — provisioning Grafana дашборда для MongoDB

set -euo pipefail

export_env

section "Установка Grafana плагина MongoDB дашборда"
# Устанавливаем официальный плагин Grafana для MongoDB
grafana-cli plugins install frser-mongodb 2>&1 | tail -3

section "Создание конфига источника данных"
mkdir -p /etc/grafana/provisioning/datasources

cat > /etc/grafana/provisioning/datasources/mongodb.yml <<'DATASOURCE_YML'
apiVersion: 1:
datasources:
  - name: MongoDB Lab 1
    type: frser-mongodb
    access: proxy
    url: http://localhost:27017
    user: ${MONGO_APP_USER}
    password: ${MONGO_APP_PASSWORD}
    isDefault: true
    jsonData:
      analytics: false
      validateQuery: true
DATASOURCE_YML

section "Создание provisioning дашборда MongoDB"
mkdir -p /etc/grafana/provisioning/dashboards

cat > /etc/grafana/provisioning/dashboards/lab1-mongodb.json <<'DASHBOARD_YML'
apiVersion: 1:
providers:
  - name: 'default'
    folder: ''
    type: file
    allowUiUpdates: true
dashboards:
  title: 'MongoDB Lab 1 — Shop Analytics'
  uid: 'lab1-mongodb'
  panels:
    - type: 'stat'
      title: 'Total Orders'
      datasource: 'MongoDB Lab 1'
      targets:
        - target: 'count()'
          refId: 'A'
    - type: 'stat'
      title: 'Delivery Rate'
      datasource: 'MongoDB Lab 1'
      targets:
        - target: 'jq() "if (_.count > 0) { _.delivered / _.total * 100 } else { 0 }"'
          refId: 'A'
    - type: 'gauge'
      title: 'Average Order Amount'
      datasource: 'MongoDB Lab 1'
      targets:
        - target: 'avg()'
          refId: 'A'
DASHBOARD_YML

section "Перезапуск Grafana"
systemctl restart grafana-server 2>&1 | tail -3

echo "✅ Grafana dashboard provisioned for MongoDB"