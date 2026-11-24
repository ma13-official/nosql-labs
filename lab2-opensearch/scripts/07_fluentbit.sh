#!/usr/bin/env bash
# Часть 3.2. Перекладчик Fluent Bit: чтение JSON-логов nginx и отправка
# в data stream `logs` OpenSearch по TLS с ролью записи.
#
# Важно: в OpenSearch 3.x типы отображения (_type) удалены, и Fluent Bit
# по умолчанию добавляет "_type" в метаданные bulk-запроса — такой запрос
# отклоняется с ошибкой "contains an unknown parameter [_type]".
# Поэтому в конфигурации обязательно присутствует Suppress_Type_Name On.
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

install_config() {
  log "Установка конфигурации Fluent Bit"
  install -m 0644 "${LAB_DIR}/fluent-bit/parsers.conf" /etc/fluent-bit/parsers-lab2.conf
  # Рендер шаблона: подставляем пользователя и пароль из .env
  sed -e "s|__OS_WRITER_USER__|${OS_WRITER_USER}|g" \
      -e "s|__OS_WRITER_PASSWORD__|${OS_WRITER_PASSWORD}|g" \
      "${LAB_DIR}/fluent-bit/lab2.conf" > /etc/fluent-bit/fluent-bit.conf
  chmod 0640 /etc/fluent-bit/fluent-bit.conf
  chown root:root /etc/fluent-bit/fluent-bit.conf
  ok "конфигурация записана (user=${OS_WRITER_USER}, index=logs, TLS on, Suppress_Type_Name on)"
}

restart() {
  systemctl enable fluent-bit >/dev/null
  systemctl restart fluent-bit
  sleep 3
  systemctl is-active --quiet fluent-bit || {
    journalctl -u fluent-bit -n 40 --no-pager | tail -25 >&2
    die "fluent-bit не запустился"
  }
  ok "fluent-bit активен"
}

verify() {
  log "Проверка доставки логов в data stream logs"

  # Контрольная запись тем же путём, что использует Fluent Bit: bulk-запрос
  # от имени log_writer. Это главная проверка прав: Fluent Bit пишет bulk-ом.
  local code
  local bulk_body="/tmp/lab2-bulk-probe.json"
  code="$(printf '%s\n' \
    '{"create":{}}' \
    '{"@timestamp":"2026-11-06T00:00:00Z","probe":true,"message":"writer-bulk-check"}' |
    curl -sS --cacert "${OS_CA}" -u "${OS_WRITER_USER}:${OS_WRITER_PASSWORD}" \
      -H 'Content-Type: application/x-ndjson' --data-binary @- \
      -o "${bulk_body}" -w '%{http_code}' \
      "https://127.0.0.1:${HTTP_PORTS[0]}/logs/_bulk" 2>/dev/null || echo 000)"
  [[ "${code}" == "200" ]] && ok "log_writer пишет bulk-ом в data stream (HTTP ${code})" \
                           || die "log_writer не может писать в data stream (HTTP ${code})"

  jq -e '.errors == false and all(.items[]; .create.status == 201)' "${bulk_body}" >/dev/null || {
    cat "${bulk_body}" >&2
    die "Bulk вернул HTTP 200, но содержит ошибки отдельных документов"
  }

  # Отдельная end-to-end проба: новая строка nginx должна попасть в logs.
  local marker uri query hits=0 i
  marker="$(date -u +%s)-${RANDOM}"
  uri="/?verification=${marker}"
  curl -fsS "http://127.0.0.1:${NGINX_PORT}${uri}" >/dev/null
  query="$(jq -n --arg uri "${uri}" '{query:{term:{uri:$uri}},size:1}')"
  for ((i=0; i<30; i++)); do
    hits="$(os_curl_auth node1 '/logs/_search' "$(admin_creds)" \
      -H 'Content-Type: application/json' -d "${query}" | jq -r '.hits.total.value // 0')"
    [[ "${hits}" -gt 0 ]] && break
    sleep 1
  done
  [[ "${hits}" -gt 0 ]] || die "Новая строка JSON-лога nginx не доставлена Fluent Bit"
  ok "nginx -> Fluent Bit -> logs: найдена уникальная URI ${uri}"

  # Сколько документов реально доехало до кластера.
  local docs
  docs="$(os_curl_auth node1 "/logs/_count" "$(admin_creds)" 2>/dev/null |
          jq -r '.count // 0' 2>/dev/null || echo 0)"
  ok "документов в data stream logs: ${docs:-0}"

  # Backing-индексы data stream.
  os_curl_auth node1 "/_data_stream/logs" "$(admin_creds)" 2>/dev/null |
    jq -r '.data_streams[0].indices[]? | "  индекс: \(.index_name)"' 2>/dev/null | head -10

  # Разбор JSON: поля nginx должны стать отдельными полями документа.
  echo "--- последний документ из nginx ---"
  os_curl_auth node1 "/logs/_search?size=1&sort=@timestamp:desc" "$(admin_creds)" 2>/dev/null |
    jq -c '.hits.hits[0]._source | {ts: .["@timestamp"], remote_addr, uri, status}' 2>/dev/null || true

  # Ошибки доставки в логе сервиса.
  if journalctl -u fluent-bit --since '-3 min' --no-pager 2>/dev/null | grep -q "HTTP status="; then
    journalctl -u fluent-bit --since '-3 min' --no-pager | grep -A2 "HTTP status=" | tail -12 >&2
    die "Fluent Bit получает ошибки при отправке в OpenSearch"
  fi
  ok "ошибок доставки в логах fluent-bit нет"
}

main() {
  install_config
  restart
  verify
}

main "$@"
