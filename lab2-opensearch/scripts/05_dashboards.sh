#!/usr/bin/env bash
# Часть 5. OpenSearch Dashboards: работа за nginx с TLS-терминацией
# (внешний порт 5601 -> Dashboards 5610 по HTTP) и авторизация в кластере.
#
# Схема доступа:
#   браузер --https--> nginx:5601 --http--> Dashboards:5610 --https--> node1:9200
#
# Версия скрипта: lab2-opensearch (2026).
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

DASH_TLS_PORT=5601
DASH_PROXY_PORT=5610
DASH_URL="https://127.0.0.1:${DASH_TLS_PORT}"

wait_for_cluster 90 || die "кластер недоступен"

log "Dashboards: конфигурация"
install -d -m 0755 "${OS_DASHBOARDS_HOME}/config"
install -d -m 0750 -o "${OS_USER}" -g "${OS_USER}" "${OS_DASHBOARDS_HOME}/data"

cat > "${OS_DASHBOARDS_HOME}/config/opensearch_dashboards.yml" <<EOF
# Управляется скриптом lab2-opensearch/scripts/05_dashboards.sh
server.host: 127.0.0.1
server.port: ${DASH_PROXY_PORT}
server.ssl.enabled: false

opensearch.hosts:
  - https://127.0.0.1:${HTTP_PORTS[0]}

opensearch.ssl.certificateAuthorities: [ "${OS_CA}" ]
opensearch.username: ${OS_ADMIN_USER}
opensearch.password: ${OS_ADMIN_PASSWORD}
opensearch.requestHeadersWhitelist: [ authorization ]
opensearch.requestTimeout: 30000
opensearch.pingTimeout: 30000

opensearch_security.multitenancy.enabled: false
opensearch_security.readonly_mode.roles: ["dashboards_user"]
EOF
ok "конфигурация Dashboards записана (Dashboards ${DASH_PROXY_PORT} -> кластер https)"

log "Dashboards: systemd-юнит"
cat > /etc/systemd/system/opensearch-dashboards.service <<EOF
[Unit]
Description=OpenSearch Dashboards (лаба 2)
After=network-online.target opensearch@node1.service
Wants=network-online.target

[Service]
Type=simple
User=${OS_USER}
Group=${OS_USER}
WorkingDirectory=${OS_DASHBOARDS_HOME}
ExecStart=${OS_DASHBOARDS_HOME}/bin/opensearch-dashboards
Restart=on-failure
RestartSec=15
TimeoutStartSec=180
Environment=OPENSEARCH_PATH_CONF=${OS_DASHBOARDS_HOME}/config

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable opensearch-dashboards >/dev/null
systemctl restart opensearch-dashboards
ok "юнит opensearch-dashboards запущен"

log "nginx: TLS-терминация для Dashboards (порт ${DASH_TLS_PORT})"
install -d -m 0755 /etc/nginx/certs
install -m 0644 "${OS_CA}" /etc/nginx/certs/opensearch-lab2-ca.crt
install -d -m 0755 /etc/nginx/sites-enabled

cat > /etc/nginx/sites-enabled/opensearch-dashboards <<EOF
server {
    listen ${DASH_TLS_PORT} ssl;
    server_name localhost;

# Для nginx берём сертификат узла node1: у него есть SAN 127.0.0.1/localhost,
# поэтому проверка TLS по CA проходит. Admin-сертификат для этого не годится:
# в нём только CN=admin, без SAN для адреса сервера.
    ssl_certificate         ${OS_CONF_ROOT}/${NODES[0]}/${NODES[0]}-cert.pem;
    ssl_certificate_key     ${OS_CONF_ROOT}/${NODES[0]}/${NODES[0]}-key.pem;
    ssl_trusted_certificate /etc/nginx/certs/opensearch-lab2-ca.crt;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;

    access_log /var/log/nginx/dashboards-access.log;
    error_log  /var/log/nginx/dashboards-error.log;

    location / {
        proxy_pass         http://127.0.0.1:${DASH_PROXY_PORT};
        proxy_http_version 1.1;
        proxy_set_header   Host              \$host;
        proxy_set_header   X-Forwarded-For   \$proxy_add_x_forwarded_for;
        proxy_set_header   X-Forwarded-Proto \$scheme;
        proxy_read_timeout 600s;
    }
}
EOF

touch /var/log/nginx/dashboards-access.log /var/log/nginx/dashboards-error.log
chown root:adm /var/log/nginx/dashboards-access.log /var/log/nginx/dashboards-error.log
chmod 0640 /var/log/nginx/dashboards-access.log /var/log/nginx/dashboards-error.log

nginx -t >/dev/null || die "конфигурация nginx некорректна"
systemctl reload-or-restart nginx
ok "nginx перезагружен"

# /api/status закрыт плагином безопасности: без учётных данных он отвечает
# 401, поэтому готовность проверяем от имени администратора.
log "Ожидание Dashboards"
status=""
for i in $(seq 1 60); do
  status="$(curl -sS --cacert "${OS_CA}" -u "${OS_ADMIN_USER}:${OS_ADMIN_PASSWORD}" \
    -o /dev/null -w '%{http_code}' "${DASH_URL}/api/status" 2>/dev/null || echo 000)"
  [[ "${status}" == "200" ]] && break
  sleep 3
done
[[ "${status}" == "200" ]] || {
  journalctl -u opensearch-dashboards -n 40 --no-pager | tail -25 >&2
  die "Dashboards не ответил кодом 200 (последний статус: ${status})"
}
ok "Dashboards доступен: ${DASH_URL} (HTTP ${status})"

log "Импорт сохранённых объектов (дашборды лабораторной)"
imported=0
for ndjson in "${LAB_DIR}"/dashboard_templates/*.ndjson; do
  [[ -f "${ndjson}" ]] || continue
  # Dashboards 3.x принимает импорт только с заголовком osd-xsrf (kbn-xsrf —
  # старое имя, его уже недостаточно: ответ 400 «Request must contain the
  # osd-xsrf header»).
  resp="$(curl -sS --cacert "${OS_CA}" -u "${OS_ADMIN_USER}:${OS_ADMIN_PASSWORD}" \
    -H 'osd-xsrf: true' -H 'kbn-xsrf: true' -F "file=@${ndjson}" \
    -w '\n%{http_code}' "${DASH_URL}/api/saved_objects/_import?overwrite=true" 2>&1)"
  code="$(printf '%s' "${resp}" | tail -n1)"
  body="$(printf '%s' "${resp}" | sed '$d')"
  if [[ "${code}" == "200" ]]; then
    # Проверяем и число ошибок импорта: ответ 200 бывает и при частичном успехе.
    errs="$(printf '%s' "${body}" | jq -r '.errors // [] | length' 2>/dev/null || echo 0)"
    ok "$(basename "${ndjson}"): успешно объектов $(printf '%s' "${body}" | jq -r '.successCount // 0'), ошибок ${errs}"
    if [[ "${errs}" != "0" ]]; then
      printf '  ошибки импорта: %s\n' "$(printf '%s' "${body}" | jq -c '.errors') " >&2
    fi
    imported=$((imported + 1))
  else
    warn "$(basename "${ndjson}"): импорт не удался, HTTP ${code}: $(printf '%s' "${body}" | head -c 300)"
  fi
done
[[ "${imported}" -gt 0 ]] && ok "импортировано файлов: ${imported}"

log "Проверка: дашборд виден в интерфейсе"
curl -sS --cacert "${OS_CA}" -u "${OS_ADMIN_USER}:${OS_ADMIN_PASSWORD}" \
  "${DASH_URL}/api/saved_objects/_find?type=dashboard&per_page=10" 2>/dev/null |
  jq -r '.saved_objects[]? | "  дашборд: \(.attributes.title) (id=\(.id))"' 2>/dev/null | head -10

ok "OpenSearch Dashboards развернут (${DASH_TLS_PORT} TLS -> Dashboards ${DASH_PROXY_PORT})"
