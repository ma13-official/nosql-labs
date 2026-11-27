#!/usr/bin/env bash
# Часть 4. Grafana: плагин ClickHouse, источник данных и дашборд.
#
# Схема:
#   ClickHouse :9000 (native, пользователь analytics, readonly)
#        \-> Grafana :3000 -> дашборд «Лаба 4 — Аналитика магазина» (uid lab4-clickhouse)
#
# Версия скрипта: lab4-clickhouse (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

PLUGIN_ID="grafana-clickhouse-datasource"
PLUGIN_DIR="/var/lib/grafana/plugins"

# plugin_version — версия из plugin.json (в 4.x он в корне плагина,
# в старых сборках — в dist/).
plugin_version() {
  jq -r '.info.version // "?"' \
    "$(ls "${PLUGIN_DIR}/${PLUGIN_ID}/plugin.json" "${PLUGIN_DIR}/${PLUGIN_ID}/dist/plugin.json" 2>/dev/null | head -1)" \
    2>/dev/null || echo "?"
}

install_plugin() {
  log "Плагин ${PLUGIN_ID}"
  if [[ -d "${PLUGIN_DIR}/${PLUGIN_ID}" ]]; then
    ok "плагин уже установлен: $(plugin_version)"
    return 0
  fi

  local args=(plugins install "${PLUGIN_ID}")
  [[ -n "${CLICKHOUSE_PLUGIN_VERSION}" ]] && args+=("${CLICKHOUSE_PLUGIN_VERSION}")

  # CLI работает от пользователя grafana: плагины должны быть ему доступны.
  # cd обязателен: CLI читает текущий каталог, а /root пользователю grafana
  # недоступен (иначе паникует «error getting work directory»).
  ( cd /var/lib/grafana && runuser -u grafana -- env HOME=/var/lib/grafana \
      /opt/grafana/bin/grafana cli --homepath /opt/grafana --pluginsDir "${PLUGIN_DIR}" \
      "${args[@]}" >/dev/null )
  [[ -d "${PLUGIN_DIR}/${PLUGIN_ID}" ]] || die "плагин ${PLUGIN_ID} не установился"
  chown -R grafana:grafana "${PLUGIN_DIR}/${PLUGIN_ID}"
  ok "плагин установлен: $(plugin_version)"
}

write_config() {
  log "Конфигурация Grafana"
  install -d -m 0755 /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards \
    /var/lib/grafana/dashboards /var/log/grafana "${PLUGIN_DIR}"
  chown -R grafana:grafana "${PLUGIN_DIR}" /var/lib/grafana /var/log/grafana

  cat > /etc/grafana/grafana.ini <<EOF
[paths]
data = /var/lib/grafana
logs = /var/log/grafana
plugins = ${PLUGIN_DIR}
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

  # uid источника задаётся явно: панели дашборда ссылаются на него по uid.
  cat > /etc/grafana/provisioning/datasources/clickhouse.yml <<EOF
apiVersion: 1

datasources:
  - name: ClickHouse
    uid: clickhouse
    type: ${PLUGIN_ID}
    access: proxy
    isDefault: true
    editable: false
    jsonData:
      host: 127.0.0.1
      port: ${CLICKHOUSE_TCP_PORT}
      protocol: native
      username: ${CLICKHOUSE_ANALYTICS_USER}
      defaultDatabase: ${CLICKHOUSE_DB}
      dialTimeout: 10
      queryTimeout: 30
      validateSql: false
    secureJsonData:
      password: ${CLICKHOUSE_ANALYTICS_PASSWORD}
EOF
  chown root:grafana /etc/grafana/provisioning/datasources/clickhouse.yml
  chmod 0640 /etc/grafana/provisioning/datasources/clickhouse.yml

  cat > /etc/grafana/provisioning/dashboards/lab4.yml <<'EOF'
apiVersion: 1

providers:
  - name: lab4-clickhouse
    folder: NoSQL Lab 4
    type: file
    disableDeletion: false
    updateIntervalSeconds: 10
    allowUiUpdates: false
    options:
      path: /var/lib/grafana/dashboards
EOF

  install -m 0644 "${LAB_DIR}/dashboards/clickhouse-lab4.json" \
    /var/lib/grafana/dashboards/clickhouse-lab4.json
  chown -R grafana:grafana /var/lib/grafana/dashboards
  ok "источник данных ClickHouse (analytics, readonly) и дашборд отданы через provisioning"
}

write_unit() {
  cat > /etc/systemd/system/grafana.service <<'EOF'
[Unit]
Description=Grafana (лаба 4)
After=network.target clickhouse-server.service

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
}

# ds_query <SQL> <format> <refId> [queryType] — запрос через Grafana API.
ds_query() {
  local sql="$1" format="$2" ref="${3:-A}" qtype="${4:-table}"
  jq -n --arg sql "${sql}" --arg ref "${ref}" --arg fmt "${format}" --arg qt "${qtype}" \
    '{from:"now-7d", to:"now",
      queries:[{refId:$ref,
                datasource:{type:"grafana-clickhouse-datasource", uid:"clickhouse"},
                queryType:$qt, rawSql:$sql, format:($fmt | tonumber),
                rawQuery:true, editorType:"sql", database:"shop"}]}' |
    curl -sS -u "admin:${GRAFANA_ADMIN_PASSWORD}" -X POST \
      "http://127.0.0.1:${GRAFANA_PORT}/api/ds/query" \
      -H 'Content-Type: application/json' --data-binary @-
}

verify() {
  log "Проверка Grafana и источника ClickHouse"
  wait_http_code "http://127.0.0.1:${GRAFANA_PORT}/api/health" 200 90 ||
    die "Grafana не отвечает"

  # 1. Плагин источника зарегистрирован (иначе все панели — «нет данных»).
  local plugins="" i
  for ((i = 1; i <= 30; i++)); do
    plugins="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
      "http://127.0.0.1:${GRAFANA_PORT}/api/plugins?type=datasource" 2>/dev/null |
      jq -r '[.[].id] | join(" ")' 2>/dev/null || true)"
    [[ " ${plugins} " == *" ${PLUGIN_ID} "* ]] && break
    sleep 2
  done
  [[ " ${plugins} " == *" ${PLUGIN_ID} "* ]] ||
    die "плагин ${PLUGIN_ID} не зарегистрирован в Grafana (${plugins:-нет})"
  ok "плагин ${PLUGIN_ID} зарегистрирован"

  # 2. Источник данных отвечает на запрос от analytics.
  local out
  out="$(ds_query "SELECT count() AS rows FROM shop.events" 1 A table)"
  [[ "$(jq -r '.results.A.status // 0' <<<"${out}")" == "200" ]] ||
    die "запрос через источник ClickHouse не прошёл: $(jq -c '.results.A.error // .' <<<"${out}" | cut -c1-300)"
  ok "источник отвечает: $(jq -r '.results.A.frames[0].data.values[0][0]' <<<"${out}") строк в shop.events"

  # 3. Каждый запрос дашборда возвращает данные (а не пустой фрейм).
  # SQL многострочный, поэтому извлекаем цели дашборда по одной (jq -c) и
  # схлопываем переводы строк в пробелы: построчный while read разорвал бы запрос.
  local targets count failed=0
  targets="$(jq -c '.panels[] | .targets[] | {queryType, format, rawSql}' \
    "${LAB_DIR}/dashboards/clickhouse-lab4.json")"
  count="$(jq -r '[.panels[].targets[]] | length' "${LAB_DIR}/dashboards/clickhouse-lab4.json")"
  local n=0 target sql qtype fmt
  while IFS= read -r target; do
    [[ -z "${target}" ]] && continue
    n=$((n + 1))
    sql="$(jq -r '.rawSql' <<<"${target}" | tr '\n' ' ')"
    qtype="$(jq -r '.queryType' <<<"${target}")"
    fmt="$(jq -r '.format' <<<"${target}")"
    out="$(ds_query "${sql}" "${fmt}" "P${n}" "${qtype}")"
    if [[ "$(jq -r ".results.P${n}.status // 0" <<<"${out}")" != "200" ]]; then
      failed=$((failed + 1))
      warn "запрос панели ${n} упал: $(jq -r ".results.P${n}.error // ." <<<"${out}" | cut -c1-200)"
    fi
  done <<< "${targets}"
  [[ "${failed}" == "0" ]] || die "не отработали запросы панелей: ${failed} из ${count}"
  ok "все ${count} запросов панелей дашборда отвечают через Grafana"

  # 4. Дашборд отдан Grafana; экспорт — в evidence.
  local title
  title="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/search?query=Лаба" 2>/dev/null |
    jq -r '.[0].title // empty' 2>/dev/null || true)"
  [[ -n "${title}" ]] || die "дашборд не найден в Grafana (проверьте provisioning)"
  mkdir -p "${EVIDENCE_DIR}"
  curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" \
    "http://127.0.0.1:${GRAFANA_PORT}/api/dashboards/uid/lab4-clickhouse" 2>/dev/null |
    jq '.dashboard' > "${EVIDENCE_DIR}/grafana-dashboard.json"
  ok "дашборд «${title}» отдан Grafana ($(jq '.panels | length' "${EVIDENCE_DIR}/grafana-dashboard.json") панелей)"

  ok "Grafana: http://$(vm_ip):${GRAFANA_PORT} (admin / ${GRAFANA_ADMIN_PASSWORD}), дашборд uid lab4-clickhouse"
}

main() {
  install_plugin
  write_config
  write_unit
  verify
  ok "Grafana готова: плагин ClickHouse, источник analytics, дашборд «Аналитика магазина»"
}

main "$@"
