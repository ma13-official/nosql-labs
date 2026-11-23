#!/usr/bin/env bash
# 05_dashboard.sh — provisioning Grafana дашборда для OpenSearch

set -euo pipefail

export_env

section "Проверка наличия плагина Grafana для OpenSearch"
# Проверяем, установлен ли уже плагин
grafana-cli plugins list 2>/dev/null | grep -q "opensearch" && \
  echo "✅ OpenSearch plugin already installed" || \
  { grafana-cli plugins install opensearch 2>&1 | tail -3; }

section "Создание конфига источника данных OpenSearch"
mkdir -p /etc/grafana/provisioning/datasources

cat > /etc/grafana/provisioning/datasources/opensearch.yml <<'DATASOURCE_YML'
apiVersion: 1:
datasources:
  - name: OpenSearch Lab 2
    type: opensearch
    access: proxy
    url: http://localhost:${OPENSEARCH_PORT_HTTP}
    user: ${OPENSEARCH_ADMIN_USER}
    password: ${OPENSEARCH_ADMIN_PASSWORD}
    isDefault: true
    jsonData:
      index: "${OPENSEARCH_INDEX}"
DATASOURCE_YML

section "Создание provisioning дашборда OpenSearch"
mkdir -p /etc/grafana/provisioning/dashboards

cat > /etc/grafana/provisioning/dashboards/lab2-opensearch.json <<'DASHBOARD_YML'
apiVersion: 1:
providers:
  - name: 'default'
    folder: ''
    type: file
    allowUiUpdates: true
dashboards:
  title: 'OpenSearch Lab 2 — Shop Analytics'
  uid: 'lab2-opensearch'
  panels:
    - type: 'stat'
      title: 'Total Orders'
      datasource: 'OpenSearch Lab 2'
      targets:
        - target: 'count()'
          refId: 'A'
    - type: 'stat'
      title: 'Delivery Rate'
      datasource: 'OpenSearch Lab 2'
      targets:
        - target: 'jq() "if (_.count > 0) { _.delivered / _.total * 100 } else { 0 }"'
          refId: 'A'
    - type: 'gauge'
      title: 'Average Order Amount'
      datasource: 'OpenSearch Lab 2'
      targets:
        - target: 'avg()'
          refId: 'A'
DASHBOARD_YML

section "Перезапуск Grafana"
systemctl restart grafana-server 2>&1 | tail -3

echo "✅ Grafana dashboard provisioned for OpenSearch"