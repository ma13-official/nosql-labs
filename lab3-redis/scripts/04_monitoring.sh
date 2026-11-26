#!/usr/bin/env bash
# Часть 4. Мониторинг: три экземпляра redis_exporter (primary, replica,
# Sentinel), Prometheus и Grafana с дашбордом «Redis и сервис кэширования».
#
# Схема:
#   Redis :6379/:6380, Sentinel :26379 -> redis_exporter :9121/:9122/:9123
#   FastAPI /metrics :8000
#        \-> Prometheus :9090 -> Grafana :3000 (дашборд uid redis-lab3)
#
# Версия скрипта: lab3-redis (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

install_exporters() {
  log "Экспортёры redis_exporter (primary, replica, sentinel)"
  [[ -x "${EXPORTER_BIN}" ]] || die "redis_exporter не установлен — запустите 01_bootstrap.sh"

  cat > /etc/systemd/system/redis-exporter-primary.service <<EOF
[Unit]
Description=redis_exporter primary (лаба 3)
After=network.target redis-lab3-primary.service

[Service]
Type=simple
User=${REDIS_USER}
Group=${REDIS_USER}
ExecStart=${EXPORTER_BIN} \\
  -redis.addr=redis://127.0.0.1:${PRIMARY_PORT} \\
  -redis.user=${REDIS_ADMIN_USER} \\
  -redis.password=${REDIS_ADMIN_PASSWORD} \\
  -web.listen-address=:${PRIMARY_EXPORTER_PORT}
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

  cat > /etc/systemd/system/redis-exporter-replica.service <<EOF
[Unit]
Description=redis_exporter replica (лаба 3)
After=network.target redis-lab3-replica.service

[Service]
Type=simple
User=${REDIS_USER}
Group=${REDIS_USER}
ExecStart=${EXPORTER_BIN} \\
  -redis.addr=redis://127.0.0.1:${REPLICA_PORT} \\
  -redis.user=${REDIS_ADMIN_USER} \\
  -redis.password=${REDIS_ADMIN_PASSWORD} \\
  -web.listen-address=:${REPLICA_EXPORTER_PORT}
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

  # Sentinel: экспортёр ходит в sentinel-инстанс отдельной учёткой requirepass,
  # оттуда приходят метрики кворума и epoch failover'ов.
  cat > /etc/systemd/system/redis-exporter-sentinel.service <<EOF
[Unit]
Description=redis_exporter sentinel (лаба 3)
After=network.target redis-lab3-sentinel@1.service

[Service]
Type=simple
User=${REDIS_USER}
Group=${REDIS_USER}
ExecStart=${EXPORTER_BIN} \\
  -redis.addr=redis://127.0.0.1:${SENTINEL_PORTS[0]} \\
  -redis.password=${SENTINEL_PASSWORD} \\
  -web.listen-address=:${SENTINEL_EXPORTER_PORT}
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

  # Юниты содержат пароли — закрываем от посторонних пользователей.
  chown root:root /etc/systemd/system/redis-exporter-*.service
  chmod 0640 /etc/systemd/system/redis-exporter-*.service

  systemctl daemon-reload
  systemctl reset-failed redis-exporter-primary redis-exporter-replica \
    redis-exporter-sentinel >/dev/null 2>&1 || true
  systemctl enable redis-exporter-primary redis-exporter-replica redis-exporter-sentinel >/dev/null
  systemctl restart redis-exporter-primary redis-exporter-replica redis-exporter-sentinel
  ok "экспортёры: :${PRIMARY_EXPORTER_PORT} (primary), :${REPLICA_EXPORTER_PORT} (replica), :${SENTINEL_EXPORTER_PORT} (sentinel)"
}

install_prometheus() {
  log "Настройка Prometheus"
  install -d -m 0755 /etc/prometheus /var/lib/prometheus
  install -m 0644 "${LAB_DIR}/prometheus/prometheus.yml" /etc/prometheus/prometheus.yml
  chown -R prometheus:prometheus /etc/prometheus /var/lib/prometheus

  cat > /etc/systemd/system/prometheus.service <<'EOF'
[Unit]
Description=Prometheus (лаба 3)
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
  systemctl reset-failed prometheus >/dev/null 2>&1 || true
  systemctl enable prometheus >/dev/null
  systemctl restart prometheus
  ok "Prometheus запущен (:${PROMETHEUS_PORT}), 4 цели: 3 redis_exporter + app"
}

install_grafana() {
  log "Настройка Grafana"
  install -d -m 0755 /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards \
    /etc/grafana/provisioning/plugins
  install -d -m 0755 /var/lib/grafana/dashboards /var/log/grafana

  # Файлы тарболла принадлежат uid из сборки (не grafana). Без этой строки
  # фоновый обновлятор плагинов падает с permission denied при каждом старте
  # и снимает с регистрации плагины источников данных — панели дашборда
  # показывают «нет данных» (проверяется в verify).
  chown -R grafana:grafana "/opt/grafana-${GRAFANA_VERSION}"

  cat > /etc/grafana/grafana.ini <<EOF
[paths]
data = /var/lib/grafana
logs = /var/log/grafana
plugins = /var/lib/grafana/plugins
provisioning = /etc/grafana/provisioning

[server]
http_addr = 0.0.0.0
http_port = ${GRAFANA_PORT}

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

  # uid источника задаётся явно: дашборд ссылается на datasource по uid.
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

  cat > /etc/grafana/provisioning/dashboards/redis.yml <<'EOF'
apiVersion: 1

providers:
  - name: redis-lab3
    folder: NoSQL Lab 3
    type: file
    disableDeletion: false
    updateIntervalSeconds: 10
    allowUiUpdates: false
    options:
      path: /var/lib/grafana/dashboards
EOF

  install -m 0644 "${LAB_DIR}/dashboards/redis-lab3.json" \
    /var/lib/grafana/dashboards/redis-lab3.json
  chown -R grafana:grafana /var/lib/grafana /var/log/grafana

  cat > /etc/systemd/system/grafana.service <<'EOF'
[Unit]
Description=Grafana (лаба 3)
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
  systemctl reset-failed grafana >/dev/null 2>&1 || true
  systemctl enable grafana >/dev/null
  systemctl restart grafana
  ok "Grafana запущена (:${GRAFANA_PORT}), дашборд отдан через provisioning"
}

verify() {
  log "Проверка мониторинга"

  # 1. Все три экземпляра экспортёра отвечают и видят свои цели.
  local port
  for port in "${PRIMARY_EXPORTER_PORT}" "${REPLICA_EXPORTER_PORT}" "${SENTINEL_EXPORTER_PORT}"; do
    local i up=""
    for ((i = 1; i <= 20; i++)); do
      up="$(curl -sS "http://127.0.0.1:${port}/metrics" 2>/dev/null | awk '/^redis_up /{print $2}' || true)"
      [[ "${up}" == "1" ]] && break
      sleep 1
    done
    [[ "${up}" == "1" ]] || die "exporter :${port} не видит свою цель (redis_up=${up:-нет})"
    ok "exporter :${port}: redis_up = 1"
  done

  # Специфика Sentinel: метрики кворума (у строки есть подписи, поэтому
  # значение — последнее поле, а не второе).
  local quorum
  quorum="$(curl -sS "http://127.0.0.1:${SENTINEL_EXPORTER_PORT}/metrics" 2>/dev/null |
    awk '/^redis_sentinel_master_ckquorum_status/{print $NF}' || true)"
  [[ "${quorum}" == "1" ]] || die "метрика кворума Sentinel недоступна или != 1 (${quorum:-нет})"
  ok "Sentinel: ckquorum_status = 1 (кворум достижим)"

  # 2. Prometheus собрал все четыре цели.
  wait_http_code "http://127.0.0.1:${PROMETHEUS_PORT}/-/ready" 200 60 ||
    die "Prometheus не отвечает"
  local up="" i
  for ((i = 1; i <= 30; i++)); do
    up="$(curl -fsS --data-urlencode 'query=count(up == 1)' \
      "http://127.0.0.1:${PROMETHEUS_PORT}/api/v1/query" 2>/dev/null |
      jq -r '.data.result[0].value[1] // "0"' 2>/dev/null || echo 0)"
    [[ "${up}" == "4" ]] && break
    sleep 2
  done
  if [[ "${up}" != "4" ]]; then
    curl -fsS "http://127.0.0.1:${PROMETHEUS_PORT}/api/v1/targets" 2>/dev/null |
      jq -r '.data.activeTargets[] | "  \(.labels.job): \(.health) \(.lastError // "")"' >&2
    die "Prometheus видит ${up:-0} живых целей из 4"
  fi
  ok "Prometheus видит все 4 цели (3 экспортера + приложение)"

  # 3. Плагин Prometheus-источника зарегистрирован и умеет отвечать на
  # запросы — иначе все панели дашборда показывают «нет данных».
  # Сканирование плагинов идёт несколько секунд после старта — ждём.
  local ds_plugin="" q_status="0" i
  for ((i = 1; i <= 30; i++)); do
    ds_plugin="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
      "http://127.0.0.1:${GRAFANA_PORT}/api/plugins?type=datasource" 2>/dev/null |
      jq -r '[.[].id] | join(" ")' 2>/dev/null || true)"
    [[ " ${ds_plugin} " == *" prometheus "* ]] && break
    sleep 2
  done
  [[ " ${ds_plugin} " == *" prometheus "* ]] ||
    die "плагин источника prometheus не зарегистрирован в Grafana (${ds_plugin:-нет})"
  q_status="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
    -X POST "http://127.0.0.1:${GRAFANA_PORT}/api/ds/query" \
    -H 'Content-Type: application/json' \
    -d '{"from":"now-5m","to":"now","queries":[{"refId":"A","datasource":{"type":"prometheus","uid":"prometheus"},"expr":"up","queryType":"range","intervalMs":15000,"maxDataPoints":100}]}' 2>/dev/null |
    jq -r '.results.A.status // "0"' 2>/dev/null || echo 0)"
  [[ "${q_status}" == "200" ]] ||
    die "запрос к Prometheus через Grafana не прошёл (status=${q_status})"
  ok "Grafana: плагин prometheus зарегистрирован, запрос через /api/ds/query проходит"

  # 4. Grafana отдаёт дашборд; кладём копию в evidence для отчёта.
  wait_http_code "http://127.0.0.1:${GRAFANA_PORT}/api/health" 200 90 ||
    die "Grafana не отвечает"
  local dash
  dash="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/search?query=Redis" 2>/dev/null |
    jq -r '.[0].title // empty' 2>/dev/null || true)"
  [[ -n "${dash}" ]] || die "дашборд не найден в Grafana (проверьте provisioning)"
  ok "Grafana отдаёт дашборд «${dash}»"

  mkdir -p "${EVIDENCE_DIR}"
  curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/dashboards/uid/redis-lab3" 2>/dev/null |
    jq '.dashboard | {title, uid, panels: (.panels | length)}' \
    > "${EVIDENCE_DIR}/grafana-dashboard.json" || true

  ok "Prometheus: http://$(vm_ip):${PROMETHEUS_PORT}"
  ok "Grafana:    http://$(vm_ip):${GRAFANA_PORT} (admin / ${GRAFANA_ADMIN_PASSWORD})"
}

main() {
  install_exporters
  install_prometheus
  install_grafana
  verify
  ok "Мониторинг развёрнут: 3 exporter'а, Prometheus, Grafana с дашбордом"
}

main "$@"
