#!/usr/bin/env bash
# Часть 2. Ролевая модель OpenSearch Security: собственные роли, пользователи
# и проверка фактических прав (а не только наличия записей).
#
# Роли:
#   logs_writer      — запись в data stream logs (Fluent Bit)
#   logs_reader      — чтение logs* (отчёты, дашборды)
#   metrics_reader   — метрики кластера и узлов (Prometheus)
#   dashboards_user  — доступ к OpenSearch Dashboards
#   lab_admin        — полный доступ (демонстрация широкой роли)
#
# Особенности Security API OpenSearch 3.8:
#   * роли и пользователи создаются через PUT (POST на этот путь даёт 405);
#   * сопоставление роль->пользователь задаётся через PUT
#     /_plugins/_security/api/rolesmapping/<роль> с полным телом
#     (PATCH без полного тела отвечает 400 «Wrong request body»);
#   * пароль нового пользователя проверяется политикой
#     plugins.security.restapi.password_validation_regex: >= 8 символов,
#     заглавная и строчная буквы, цифра и спецсимвол, без имени пользователя.
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

wait_for_cluster 60 || die "кластер недоступен"

# ---------- роли ----------
# make_role <имя> <описание> <cluster_permissions> <index_pattern> <index_privileges>
make_role() {
  local name="$1" desc="$2" cluster_perms="$3" pattern="$4" index_perms="$5"
  local code
  code="$(os_api PUT "/_plugins/_security/api/roles/${name}" "$(cat <<EOF
{
  "description": "${desc}",
  "cluster_permissions": [${cluster_perms}],
  "index_permissions": [
    {
      "index_patterns": [${pattern}],
      "dls": "",
      "fls": [],
      "masked_fields": [],
      "allowed_actions": [${index_perms}]
    }
  ],
  "tenant_permissions": []
}
EOF
)")"
  expect_status "роль ${name}" "${code}"
}

# ---------- пользователи ----------
# make_user <логин> <пароль> <роль> <описание>
make_user() {
  local user="$1" pass="$2" role="$3" desc="$4" code
  code="$(os_api PUT "/_plugins/_security/api/internalusers/${user}" "$(cat <<EOF
{
  "password": "${pass}",
  "backend_roles": [],
  "attributes": {
    "description": "${desc}"
  },
  "description": "${desc}"
}
EOF
)")"
  expect_status "пользователь ${user}" "${code}"

  # Ровно один пользователь на роль, поэтому PUT с полным телом идемпотентен
  # и не затирает сопоставления других ролей.
  code="$(os_api PUT "/_plugins/_security/api/rolesmapping/${role}" "$(cat <<EOF
{
  "backend_roles": [],
  "hosts": [],
  "users": ["${user}"],
  "and_backend_roles": []
}
EOF
)")"
  expect_status "сопоставление ${role} -> ${user}" "${code}"
}

# ---------- проверка прав ----------
# probe <логин> <пароль> <метод> <путь> <ожидаемые коды через запятую> <описание>
# Возвращает фактический HTTP-код в PROBE_CODE. Для пишущих методов
# отправляется JSON-тело: без него OpenSearch отвечает 400 «request body is required».
probe() {
  local user="$1" pass="$2" method="$3" path="$4" want="$5" desc="$6"
  local args=(-sS --cacert "${OS_CA}" -u "${user}:${pass}" -X "${method}"
              -H 'Content-Type: application/json' -o /dev/null -w '%{http_code}')
  [[ "${method}" == "POST" || "${method}" == "PUT" ]] && args+=(-d '{"probe":true}')
  PROBE_CODE="$(curl "${args[@]}" "https://127.0.0.1:${HTTP_PORTS[0]}${path}" 2>/dev/null || echo 000)"
  if [[ ",${want}," == *",${PROBE_CODE},"* ]]; then
    ok "${desc}: HTTP ${PROBE_CODE} (ожидали ${want})"
  else
    die "${desc}: HTTP ${PROBE_CODE}, ожидали ${want}"
  fi
}

# Тонкость прав на запись: одиночный POST /<index>/_doc, как и bulk-запрос
# Fluent Bit, OpenSearch проверяет по действию indices:data/write/bulk —
# ОДНОВРЕМЕННО на кластерном и на индексном уровне. Поэтому писателю нужна
# группа cluster_composite_ops (в ней есть indices:data/write/bulk) плюс
# индексные действия create_index и index (индексация, bulk, mapping/put).
# Без cluster_composite_ops любой ответ — 403 «no permissions for
# [indices:data/write/bulk]», даже если индексные права выданы полностью.
log "Создание ролей"
make_role "logs_writer"     "Запись в data stream logs (Fluent Bit)" \
          '"cluster_monitor","cluster_composite_ops"' '"logs*"' \
          '"create_index","index"'
make_role "logs_reader"     "Чтение индексов logs* (отчёты)" \
          '"cluster_monitor"' '"logs*"' '"read"'
# Плагин prometheus-exporter собирает метрики узлов через индексы, поэтому
# кроме кластерных прав пользователю нужно indices:monitor/stats на все
# индексы. Ровно это действие, без чтения данных: читать логи он не может.
make_role "metrics_reader"  "Метрики кластера и узлов (Prometheus)" \
          '"cluster:monitor/*","cluster:admin/opensearch/prometheus/metrics"' '"*"' \
          '"indices:monitor/stats"'
make_role "dashboards_user" "Доступ к OpenSearch Dashboards" \
          '"cluster_monitor"' '"logs*"' '"read"'
make_role "lab_admin"       "Полный доступ ко всем индексам и API" \
          '"*"' '"*"' '"*"'

log "Создание пользователей и назначение ролей"
make_user "${OS_WRITER_USER}"   "${OS_WRITER_PASSWORD}"   "logs_writer"     "Перекладчик Fluent Bit"
make_user "${OS_READER_USER}"   "${OS_READER_PASSWORD}"   "logs_reader"     "Чтение логов для отчётов"
make_user "${OS_METRICS_USER}"  "${OS_METRICS_PASSWORD}"  "metrics_reader"  "Сбор метрик Prometheus"
make_user "${OS_DASH_USER}"     "${OS_DASH_PASSWORD}"     "dashboards_user" "Пользователь Dashboards"
make_user "${OS_OPERATOR_USER}" "${OS_OPERATOR_PASSWORD}" "lab_admin"       "Оператор лабораторной"

log "Проверка фактических прав"
# Писатель: может создать документ в logs*. Чтобы проверка не мешала создать
# data stream `logs` в шаге 08, пишем в служебный индекс logs-check и убираем его.
probe "${OS_WRITER_USER}" "${OS_WRITER_PASSWORD}" POST "/logs-check/_doc" \
      "201" "writer пишет в logs*"
os_api DELETE "/logs-check" "" >/dev/null
probe "${OS_WRITER_USER}" "${OS_WRITER_PASSWORD}" GET "/_plugins/_security/api/roles" \
      "403" "writer не читает роли"
probe "${OS_WRITER_USER}" "${OS_WRITER_PASSWORD}" GET "/_plugins/_security/api/audit" \
      "403" "writer не читает настройки аудита"

# Читатель: только чтение.
probe "${OS_READER_USER}" "${OS_READER_PASSWORD}" GET "/logs-check/_count" \
      "404" "reader видит отсутствие служебного индекса (нет прав на создание)"
probe "${OS_READER_USER}" "${OS_READER_PASSWORD}" POST "/logs-check/_doc" \
      "403" "reader не пишет в logs*"
probe "${OS_READER_USER}" "${OS_READER_PASSWORD}" GET "/_plugins/_security/api/roles" \
      "403" "reader не читает роли"

# Метрики: видит состояние кластера и метрики, но не пишет.
probe "${OS_METRICS_USER}" "${OS_METRICS_PASSWORD}" GET "/_cluster/health" \
      "200" "metrics_reader видит health"
probe "${OS_METRICS_USER}" "${OS_METRICS_PASSWORD}" GET "/_prometheus/metrics" \
      "200" "metrics_reader собирает метрики узлов"
probe "${OS_METRICS_USER}" "${OS_METRICS_PASSWORD}" POST "/logs-check/_doc" \
      "403" "metrics_reader не пишет"
probe "${OS_METRICS_USER}" "${OS_METRICS_PASSWORD}" GET "/logs/_search" \
      "403" "metrics_reader не читает логи"

# Пользователь Dashboards: читает логи, но не управляет кластером.
probe "${OS_DASH_USER}" "${OS_DASH_PASSWORD}" GET "/_cat/indices?v" \
      "403" "dash_user не видит служебные индексы кластера"

# Оператор лабораторной: полный доступ.
probe "${OS_OPERATOR_USER}" "${OS_OPERATOR_PASSWORD}" GET "/_plugins/_security/api/roles" \
      "200" "lab_admin читает роли"
probe "${OS_OPERATOR_USER}" "${OS_OPERATOR_PASSWORD}" GET "/_cat/indices?v" \
      "200" "lab_admin видит индексы"

log "Итог"
# Security API отдаёт объект «имя -> описание», а не массив с полем name.
os_curl_auth node1 "/_plugins/_security/api/roles" "$(admin_creds)" |
  jq -r 'to_entries[] | select(.value.reserved | not) | "  роль: \(.key) — \(.value.description)"' 2>/dev/null
os_curl_auth node1 "/_plugins/_security/api/internalusers" "$(admin_creds)" |
  jq -r 'to_entries[] | "  пользователь: \(.key) — \(.value.description // "")"' 2>/dev/null

ok "RBAC настроена: 5 собственных ролей и 5 пользователей, права проверены запросами"
