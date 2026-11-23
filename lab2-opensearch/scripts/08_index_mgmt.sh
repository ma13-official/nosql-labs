#!/usr/bin/env bash
# Часть 3.3–3.4. Шаблон индекса, data stream `logs` и ISM-политика хранения:
# ротация при 1 МБ основного шарда или возрасте 5 минут, переезд старых
# индексов на тёплый узел (node.attr.temp=warm), удаление через 12 минут.
#
# Особенности OpenSearch 3.8 + ISM, учтённые в конфигурации:
#   * ISM выполняет действия ТЕКУЩЕГО состояния, и только затем проверяет
#     условия перехода, поэтому размещение hot/warm задаётся действием
#     allocation в каждом состоянии;
#   * узел выбирается по атрибуту node.attr.temp, а не по роли data_hot/
#     data_warm — в OpenSearch 3.x таких ролей нет;
#   * rollover-действие НЕ отключается настройкой rollover_skip: она
#     пропускает ротацию и у write-индекса тоже, после чего ISM помечает
#     индекс как «уже прокрученный», переводит его в warm и не может удалить
#     («is the write index for data stream and cannot be deleted»).
#     Без неё ISM сам прокручивает data stream и корректно обрабатывает
#     старые backing-индексы: у них в состоянии warm действия rollover нет;
#   * data stream для шаблона должен ещё не существовать: index `logs`,
#     созданный вручную, блокирует создание data stream с тем же именем.
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

wait_for_cluster 90 || die "кластер недоступен"

log "Шаблон индекса для логов nginx (data stream logs)"
expect_status "шаблон nginx-logs-template" \
  "$(os_api PUT "/_index_template/nginx-logs-template" '{
  "index_patterns": ["logs"],
  "priority": 100,
  "data_stream": {},
  "template": {
    "settings": {
      "number_of_shards": 1,
      "number_of_replicas": 0,
      "index.routing.allocation.require.temp": "hot"
    },
    "mappings": {
      "properties": {
        "@timestamp": { "type": "date" },
        "remote_addr": { "type": "ip" },
        "host": { "type": "keyword" },
        "method": { "type": "keyword" },
        "uri": { "type": "keyword" },
        "status": { "type": "integer" },
        "body_bytes_sent": { "type": "integer" },
        "request_time": { "type": "float" },
        "http_user_agent": { "type": "text" },
        "request_id": { "type": "keyword" }
      }
    }
  }
}')"

# Обновление существующей ISM-политики требует _seq_no и _primary_term,
# иначе PUT отвечает 409 version_conflict_engine_exception. Поэтому при
# повторном запуске читаем метаданные политики и передаём их параметрами.
POLICY_META=""
POLICY_META="$(os_curl_auth node1 "/_plugins/_ism/policies/logs-ism" "$(admin_creds)" 2>/dev/null |
  jq -r '"\(._seq_no) \(._primary_term)"' 2>/dev/null || true)"
POLICY_QUERY=""
if [[ -n "${POLICY_META}" && "${POLICY_META}" != "null null" ]]; then
  POLICY_QUERY="?if_seq_no=${POLICY_META%% *}&if_primary_term=${POLICY_META##* }"
fi

log "ISM-политика хранения (hot -> warm -> delete)"
expect_status "политика logs-ism" \
  "$(os_api PUT "/_plugins/_ism/policies/logs-ism${POLICY_QUERY}" '{
  "policy": {
    "description": "Ротация при 1 МБ или 5 минутах, переезд на тёплый узел, удаление через 12 минут",
    "default_state": "hot",
    "states": [
      {
        "name": "hot",
        "actions": [
          { "allocation": { "require": { "temp": "hot" } } },
          { "rollover": { "min_primary_shard_size": "1mb", "min_index_age": "5m" } }
        ],
        "transitions": [
          { "state_name": "warm", "conditions": { "min_index_age": "5m" } }
        ]
      },
      {
        "name": "warm",
        "actions": [
          { "allocation": { "require": { "temp": "warm" } } }
        ],
        "transitions": [
          { "state_name": "delete", "conditions": { "min_index_age": "12m" } }
        ]
      },
      {
        "name": "delete",
        "actions": [ { "delete": {} } ],
        "transitions": []
      }
    ],
    "ism_template": {
      "index_patterns": ["logs", ".ds-logs-*"],
      "priority": 100
    }
  }
}')"

# Индекс `logs` мог остаться от ручных экспериментов и мешает data stream.
if os_curl_auth node1 "/_data_stream/logs" "$(admin_creds)" 2>/dev/null | jq -e '.data_streams[0]' >/dev/null 2>&1; then
  ok "data stream logs уже существует"
else
  if curl -sS --cacert "${OS_CA}" -u "$(admin_creds)" -o /dev/null -w '%{http_code}' \
       "https://127.0.0.1:${HTTP_PORTS[0]}/logs" | grep -qx 200; then
    warn "найден обычный индекс logs от прошлых запусков — удаляю, иначе data stream не создать"
    os_api DELETE "/logs" "" >/dev/null
  fi
  log "Создание data stream logs"
  expect_status "data stream logs" "$(os_api PUT "/_data_stream/logs" "")"
fi

log "Проверка результата"
echo "--- шаблон ---"
os_curl_auth node1 "/_index_template/nginx-logs-template" "$(admin_creds)" |
  jq -c '.index_templates[0] | {name, patterns: .index_template.index_patterns,
         data_stream: .index_template.data_stream}'
echo "--- data stream ---"
os_curl_auth node1 "/_data_stream/logs" "$(admin_creds)" |
  jq -c '.data_streams[0] | {name, backing: [.indices[].index_name]}'
echo "--- ISM на backing-индексах ---"
os_curl_auth node1 "/_plugins/_ism/explain/.ds-logs-*" "$(admin_creds)" 2>/dev/null |
  jq -r 'to_entries[] | select(.key | startswith(".ds-")) |
         "  \(.key): policy=\(.value.policy_id // "-") state=\(.value.policy_invoked_state // .value.state.name // "-")"' 2>/dev/null |
  head -10

ok "Шаблон, data stream и ISM-политика созданы"
