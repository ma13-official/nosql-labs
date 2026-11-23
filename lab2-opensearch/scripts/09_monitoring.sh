#!/usr/bin/env bash
# Часть 4. Мониторинг OpenSearch: плагин prometheus-exporter (эндпоинт
# /_prometheus/metrics), Prometheus и Grafana с готовым дашбордом.
#
# Схема:
#   OpenSearch (3 узла, HTTPS + basic auth) -> Prometheus (scrape) -> Grafana
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

PLUGIN_DIR="${OS_HOME}/plugins/prometheus-exporter"
NEED_RESTART=0

install_plugin() {
  log "Плагин prometheus-exporter ${PROM_EXPORTER_VERSION}"
  if [[ -d "${PLUGIN_DIR}" ]]; then
    ok "плагин уже установлен"
    return 0
  fi
  local url="https://github.com/opensearch-project/opensearch-prometheus-exporter/releases/download/${PROM_EXPORTER_VERSION}/prometheus-exporter-${PROM_EXPORTER_VERSION}.zip"
  "${OS_HOME}/bin/opensearch-plugin" install -b "${url}" 2>&1 | tail -3
  [[ -d "${PLUGIN_DIR}" ]] || die "плагин не установился (проверьте доступ к GitHub Releases)"
  # Плагин подхватывается только при старте узла.
  NEED_RESTART=1
  ok "плагин установлен"
}

restart_nodes() {
  [[ "${NEED_RESTART}" == "1" ]] || { ok "перезапуск узлов не требуется"; return 0; }
  log "Перезапуск узлов для подключения плагина"
  local cn
  for cn in node2 node3 node1; do
    systemctl restart "opensearch@${cn}"
    sleep 5
  done
  wait_for_nodes "${#NODES[@]}" 90 || die "кластер не восстановился после перезапуска"
}

install_prometheus() {
  log "Настройка Prometheus"
  install -d -m 0755 /etc/prometheus/certs
  install -m 0644 "${OS_CA}" /etc/prometheus/certs/root-ca.pem
  install -d -m 0755 /var/lib/prometheus
  chown -R prometheus:prometheus /etc/prometheus /var/lib/prometheus

  cat > /etc/prometheus/prometheus.yml <<EOF
# Управляется скриптом lab2-opensearch/scripts/09_monitoring.sh
global:
  scrape_interval: 5s
  evaluation_interval: 15s

scrape_configs:
  - job_name: opensearch
    scheme: https
    metrics_path: /_prometheus/metrics
    scrape_interval: 10s
    basic_auth:
      # Отдельный пользователь с ролью metrics_reader: только метрики,
      # без доступа к данным и без права записи.
      username: ${OS_METRICS_USER}
      password: ${OS_METRICS_PASSWORD}
    tls_config:
      ca_file: /etc/prometheus/certs/root-ca.pem
      server_name: localhost
    static_configs:
      - targets: ["localhost:9200", "localhost:9201", "localhost:9202"]
        labels:
          cluster: ${CLUSTER_NAME}
EOF
  chown prometheus:prometheus /etc/prometheus/prometheus.yml

  cat > /etc/systemd/system/prometheus.service <<'EOF'
[Unit]
Description=Prometheus (лаба 2)
After=network.target

[Service]
Type=simple
User=prometheus
Group=prometheus
ExecStart=/opt/prometheus/prometheus \
  --config.file=/etc/prometheus/prometheus.yml \
  --storage.tsdb.path=/var/lib/prometheus \
  --storage.tsdb.retention.time=15d \
  --web.listen-address=0.0.0.0:9090
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable prometheus >/dev/null
  systemctl restart prometheus
  ok "Prometheus запущен (9090), 3 цели job=opensearch"
}

install_grafana() {
  log "Настройка Grafana"
  install -d -m 0755 /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards
  install -d -m 0755 /var/lib/grafana/dashboards /var/log/grafana

  cat > /etc/grafana/grafana.ini <<EOF
[paths]
data = /var/lib/grafana
logs = /var/log/grafana
plugins = /var/lib/grafana/plugins
provisioning = /etc/grafana/provisioning

[server]
http_addr = 0.0.0.0
http_port = 3000

[security]
admin_user = admin
admin_password = ${GRAFANA_ADMIN_PASSWORD}

[auth.anonymous]
enabled = true
org_name = Main Org.
org_role = Viewer

[analytics]
reporting_enabled = false
check_for_updates = false
EOF
  chown root:grafana /etc/grafana/grafana.ini
  chmod 0640 /etc/grafana/grafana.ini

  # uid задаётся явно: дашборд ссылается на источник данных по uid, а не по
  # имени, поэтому переименование источника в UI не сломает панели.
  cat > /etc/grafana/provisioning/datasources/prometheus.yml <<'EOF'
apiVersion: 1

datasources:
  - name: Prometheus
    uid: prometheus
    type: prometheus
    access: proxy
    url: http://127.0.0.1:9090
    isDefault: true
    editable: false
EOF

  cat > /etc/grafana/provisioning/dashboards/opensearch.yml <<'EOF'
apiVersion: 1

providers:
  - name: opensearch-lab2
    folder: NoSQL Lab 2
    type: file
    disableDeletion: false
    updateIntervalSeconds: 10
    allowUiUpdates: false
    options:
      path: /var/lib/grafana/dashboards
EOF

  install -m 0644 "${LAB_DIR}/monitoring/grafana/dashboards/opensearch-lab2.json" \
    /var/lib/grafana/dashboards/opensearch-lab2.json
  chown -R grafana:grafana /var/lib/grafana /var/log/grafana

  cat > /etc/systemd/system/grafana.service <<'EOF'
[Unit]
Description=Grafana (лаба 2)
After=network.target prometheus.service

[Service]
Type=simple
User=grafana
Group=grafana
WorkingDirectory=/opt/grafana
ExecStart=/opt/grafana/bin/grafana server --homepath /opt/grafana --config /etc/grafana/grafana.ini
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable grafana >/dev/null
  systemctl restart grafana
  ok "Grafana запущена (3000), дашборд отдан через provisioning"
}

wait_http() {
  local url="$1" attempts="${2:-60}" i
  for ((i = 1; i <= attempts; i++)); do
    curl -fsS "${url}" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

verify() {
  log "Проверка мониторинга"

  # 1. Метрики доступны пользователю мониторинга и недоступны для записи.
  local code lines
  code="$(curl -sS --cacert "${OS_CA}" -u "${OS_METRICS_USER}:${OS_METRICS_PASSWORD}" \
    -o /tmp/os_metrics.txt -w '%{http_code}' \
    "https://127.0.0.1:${HTTP_PORTS[0]}/_prometheus/metrics" 2>/dev/null || echo 000)"
  [[ "${code}" == "200" ]] || die "метрики недоступны для ${OS_METRICS_USER} (HTTP ${code})"
  lines="$(grep -c '^opensearch_' /tmp/os_metrics.txt || true)"
  ok "metrics_reader читает /_prometheus/metrics (HTTP 200, строк opensearch_*: ${lines})"

  code="$(curl -sS --cacert "${OS_CA}" -u "${OS_METRICS_USER}:${OS_METRICS_PASSWORD}" -X POST \
    -H 'Content-Type: application/json' -d '{}' -o /dev/null -w '%{http_code}' \
    "https://127.0.0.1:${HTTP_PORTS[0]}/logs/_doc" 2>/dev/null || echo 000)"
  [[ "${code}" == "403" ]] || die "metrics_reader неожиданно может писать в logs (HTTP ${code})"
  ok "metrics_reader не имеет прав на запись (403)"

  # 2. Prometheus собрал все три цели.
  wait_http "http://127.0.0.1:9090/-/ready" 60 || die "Prometheus не отвечает"
  local up="" i
  for ((i = 1; i <= 30; i++)); do
    up="$(curl -fsS --data-urlencode 'query=count(up{job="opensearch"} == 1)' \
      'http://127.0.0.1:9090/api/v1/query' 2>/dev/null |
      jq -r '.data.result[0].value[1] // "0"' 2>/dev/null || echo 0)"
    [[ "${up}" == "${#NODES[@]}" ]] && break
    sleep 2
  done
  [[ "${up}" == "${#NODES[@]}" ]] || {
    curl -fsS 'http://127.0.0.1:9090/api/v1/targets' 2>/dev/null | jq -r '.data.activeTargets[] | "  \(.labels.instance): \(.health) \(.lastError // "")"' >&2
    die "Prometheus видит ${up} живых целей из ${#NODES[@]}"
  }
  ok "Prometheus видит все ${#NODES[@]} узла OpenSearch (up == 1)"

  # 3. Grafana отдаёт дашборд.
  wait_http "http://127.0.0.1:3000/api/health" 90 || die "Grafana не отвечает"
  local dash
  dash="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
    'http://127.0.0.1:3000/api/search?query=OpenSearch%203.8' 2>/dev/null |
    jq -r '.[0].title // empty' 2>/dev/null || true)"
  [[ -n "${dash}" ]] || die "дашборд не найден в Grafana (проверьте provisioning)"
  ok "Grafana отдаёт дашборд «${dash}»"

  local host
  host="$(hostname -I | awk '{print $1}')"
  ok "Prometheus: http://${host}:9090"
  ok "Grafana:    http://${host}:3000 (admin / ${GRAFANA_ADMIN_PASSWORD})"
}

main() {
  install_plugin
  restart_nodes
  install_prometheus
  install_grafana
  verify
}

main "$@"
