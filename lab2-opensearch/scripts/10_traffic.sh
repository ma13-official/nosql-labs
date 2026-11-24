#!/usr/bin/env bash
# Часть 5.1. Генерация трафика nginx и наблюдение за ISM-политикой:
# ротация при 1 МБ или 1 минуте, переезд старых индексов на тёплый узел,
# удаление через 10 минут.
#
# Использование:
#   ./scripts/10_traffic.sh [запросов] [секунд_наблюдения]
#   WAIT_DELETE=1 ./scripts/10_traffic.sh 6000 700   # дождаться удаления
#
# Запросы идут на nginx (порт 80), потому что именно они попадают в JSON-лог,
# откуда их забирает Fluent Bit.
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

REQUESTS="${1:-6000}"
OBSERVE_SECONDS="${2:-150}"
CREDS="$(admin_creds)"

# state_of <индекс> — состояние ISM и узел размещения одной строкой.
state_of() {
  local idx="$1" explain state node
  explain="$(os_curl_auth node1 "/_plugins/_ism/explain/${idx}" "${CREDS}" 2>/dev/null)"
  # У только что созданного индекса состояния ещё нет (политика применена, но
  # задача ISM его не обработала), у переходного — нет .state.name, зато есть
  # .transition_to. Обрабатываем оба случая, иначе в отчёте появляется «-».
  state="$(printf '%s' "${explain}" | jq -r --arg i "${idx}" '
    .[$i] |
    if .state.name then .state.name
    elif .transition_to then "→" + .transition_to
    elif .policy_id then "ожидает"
    else "?" end' 2>/dev/null)"
  node="$(os_curl_auth node1 "/_cat/shards/${idx}?h=node&format=json" "${CREDS}" 2>/dev/null |
    jq -r '.[0].node // "-"' 2>/dev/null)"
  printf '%-22s состояние=%-8s узел=%s\n' "${idx}" "${state:-?}" "${node:-?}"
}

gen() {
  local n="$1" i code errors=0
  log "Генерация ${n} запросов к nginx (${n} строк JSON-лога)"
  for ((i = 1; i <= n; i++)); do
    code="$(curl -sS -o /dev/null -w '%{http_code}' \
      "http://127.0.0.1:${NGINX_PORT}/?req=${i}" 2>/dev/null || echo 000)"
    [[ "${code}" == "200" ]] || errors=$((errors + 1))
  done
  ok "запросов выполнено: ${n}, не-200 ответов: ${errors}"
  sleep 5
}

report() {
  log "Состояние data stream и ISM"
  os_curl_auth node1 "/_data_stream/logs" "${CREDS}" 2>/dev/null |
    jq -r '"  data stream: \(.data_streams[0].name), generation=\(.data_streams[0].generation), backing-индексов=\(.data_streams[0].indices | length)"' 2>/dev/null
  os_curl_auth node1 "/logs/_count" "${CREDS}" 2>/dev/null | jq -r '"  документов: \(.count)"' 2>/dev/null
  echo "  размещение backing-индексов:"
  local idx
  for idx in $(os_curl_auth node1 "/_data_stream/logs" "${CREDS}" 2>/dev/null |
                 jq -r '.data_streams[0].indices[].index_name' 2>/dev/null); do
    printf '    '
    state_of "${idx}"
  done
}

# Наблюдение: печатает строку только при изменении набора индексов или их
# состояний, чтобы вывод не разрастался при опросе каждые 15 секунд.
observe() {
  local deadline=$((SECONDS + $1)) prev="" now idx
  log "Наблюдение за ISM ${1} с (интервал задач ISM = ${ISM_JOB_INTERVAL} мин)"
  while ((SECONDS < deadline)); do
    now=""
    for idx in $(os_curl_auth node1 "/_data_stream/logs" "${CREDS}" 2>/dev/null |
                   jq -r '.data_streams[0].indices[].index_name' 2>/dev/null); do
      now+="$(state_of "${idx}")"$'\n'
    done
    if [[ "${now}" != "${prev}" ]]; then
      [[ -n "${prev}" ]] && echo "  --- изменение $(date -u +%H:%M:%SZ) ---"
      printf '%s' "${now}"
      prev="${now}"
    fi
    sleep 15
  done
}

main() {
  report
  gen "${REQUESTS}"
  report
  observe "${OBSERVE_SECONDS}"
  report

  if [[ "${WAIT_DELETE:-0}" == "1" ]]; then
    log "WAIT_DELETE=1: наблюдаем удаление: порог 10 минут плюс задержка задач ISM"
    observe 720
    report
  fi
  ok "Трафик сгенерирован, ISM-политика проверена"
}

main "$@"
