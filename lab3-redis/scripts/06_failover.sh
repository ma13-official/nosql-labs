#!/usr/bin/env bash
# Часть 6. Автоматический failover Sentinel: проверка, что система
# переживает отказ primary'я без отказов в обслуживании.
#
# Сценарий:
#   1. Стоп primary (:6379). Sentinel считает его недоступным через 5 с
#      (down-after-milliseconds) и по кворуму 2 из 3 объявляет master'ом
#      replica (:6380) — обычно в течение 10-15 с.
#   2. Всё это время на сервис идёт нагрузка wrk: приложение обязано
#      отдавать только 2xx/4xx. Пока Redis недоступен, запросы обслуживаются
#      из PostgreSQL (ошибки кэша считаются, 5xx быть не должно).
#   3. Остановленный primary поднимается как реплика нового master'а.
#   4. SENTINEL FAILOVER — управляемый обратный переход на :6379.
#   5. Итоговая топология идентична исходной: 6379 — master, 6380 — slave.
#
# Доказательства: evidence/failover.txt; на дашборде Grafana момент перехода
# виден по ступеньке redis_sentinel_master_config_epoch и падению redis_up
# у primary.
#
# Версия скрипта: lab3-redis (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

REPORT="${EVIDENCE_DIR}/failover.txt"
WRK_OUT="/tmp/lab3_wrk_failover.txt"

command -v wrk >/dev/null 2>&1 || die "wrk не установлен (запустите 01_bootstrap.sh)"

# rep <строка> — строка и в stdout, и в отчёт.
rep() { printf '%s\n' "$*" | tee -a "${REPORT}"; }

master_addr() {
  scli "${SENTINEL_PORTS[0]}" SENTINEL GET-MASTER-ADDR-BY-NAME "${MASTER_NAME}" 2>/dev/null |
    paste -sd: - || true
}

snapshot() {
  SN_H="$(app_metric cache_lookups_total '{result="hit"}')"
  SN_M="$(app_metric cache_lookups_total '{result="miss"}')"
  SN_E="$(app_metric cache_lookups_total '{result="error"}')"
  SN_5XX="$(app_metric http_requests_total '{status="5xx"}')"
  SN_SE="$(app_metric cache_set_errors_total)"
}

info_role() {  # <порт> -> role (и link=..., если репликация видна в INFO)
  rcli "$1" INFO replication 2>/dev/null | tr -d '\r' |
    awk -F: '/^role:/ { r = $2 } /^master_link_status:/ { l = $2 } END {
      if (l != "") printf "%s (link=%s)", r, l
      else printf "%s", r
    }' || true
}

main() {
  mkdir -p "${EVIDENCE_DIR}"
  {
    echo "Лабораторная №3 — аварийный failover Sentinel"
    echo "хост: $(hostname) ($(vm_ip)), дата: $(date -u +%FT%TZ)"
    echo "параметры: down-after 5000 мс, failover-timeout 10000 мс, кворум 2 из 3"
  } | tee "${REPORT}"

  # ---- 0. Исходное состояние ----
  wait_http_code "http://127.0.0.1:${APP_PORT}/healthz" 200 30 ||
    die "сервис не отвечает — сначала выполните 03_app.sh"
  local addr
  addr="$(master_addr)"
  [[ "${addr}" == "127.0.0.1:${PRIMARY_PORT}" ]] ||
    die "исходный master ${addr:-?} != 127.0.0.1:${PRIMARY_PORT} — топология не восстановлена (перезапустите 02_redis.sh)"
  rep "0. Исходная топология: master $(master_addr), $(info_role "${PRIMARY_PORT}"), $(info_role "${REPLICA_PORT}")"
  snapshot
  local h0="${SN_H}" m0="${SN_M}" e0="${SN_E}" x50="${SN_5XX}" se0="${SN_SE}"

  # ---- 1. Остановка primary + 2. нагрузка во время выборов ----
  rep "1. Останавливаем redis-lab3-primary в $(date -u +%H:%M:%SZ)"
  local failover_started=${SECONDS}
  systemctl stop redis-lab3-primary
  rep "   primary остановлен; запускаем wrk на 20 с (перекрывает окно выборов)"

  wrk -t1 -c20 -d20s -s "${LAB_DIR}/loadtest/bench.lua" "http://127.0.0.1:${APP_PORT}" \
    > "${WRK_OUT}" 2>&1 &
  local wrk_pid=$!

  if wait_sentinel_master "${SENTINEL_PORTS[0]}" "127.0.0.1:${REPLICA_PORT}" 40; then
    local failover_seconds=$((SECONDS - failover_started))
    rep "2. Sentinel объявил master 127.0.0.1:${REPLICA_PORT} в $(date -u +%H:%M:%SZ), elapsed=${failover_seconds}s"
    [[ "${failover_seconds}" -le 15 ]] || die "failover занял ${failover_seconds} с, требование <= 15 с"
  else
    wait "${wrk_pid}" || true
    tee -a "${REPORT}" < "${WRK_OUT}"
    die "Sentinel не переключил master за 40 с"
  fi

  local wrk_rc=0
  wait "${wrk_pid}" || wrk_rc=$?
  tee -a "${REPORT}" < "${WRK_OUT}"
  [[ "${wrk_rc}" == "0" ]] || die "wrk во время failover завершился с кодом ${wrk_rc}"

  # Нагрузка в окне отказа: не-2xx/сокеты должны отсутствовать.
  local non2xx socks
  non2xx="$(awk '/Non-2xx or 3xx responses/ { print $NF }' "${WRK_OUT}")"
  socks="$(awk '/Socket errors:/ {
      line = $0
      gsub(/[^0-9]+/, " ", line)
      n = split(line, a, " ")
      s = 0
      for (i = 1; i <= n; i++) s += a[i]
      print s
      exit
    }' "${WRK_OUT}")"
  : "${non2xx:=0}" "${socks:=0}"
  [[ "${non2xx}" == "0" ]] || die "во время failover были не-2xx ответы: ${non2xx}"
  [[ "${socks}" == "0" ]] || die "во время failover были ошибки сокетов: ${socks}"
  rep "   wrk во время failover: не-2xx ${non2xx}, ошибки сокетов ${socks} — обслуживание не прерывалось"

  # ---- 3. Старый primary возвращается репликой ----
  rep "3. Поднимаем старый primary как реплику нового master'а"
  systemctl start redis-lab3-primary
  local i ok_repl=""
  for ((i = 1; i <= 15; i++)); do
    if rcli "${PRIMARY_PORT}" REPLICAOF "127.0.0.1" "${REPLICA_PORT}" >/dev/null 2>&1; then
      ok_repl=1
      break
    fi
    sleep 1
  done
  [[ "${ok_repl}" == "1" ]] || die "старый primary не принимает REPLICAOF"
  for ((i = 1; i <= 45; i++)); do
    [[ "$(rcli "${PRIMARY_PORT}" INFO replication 2>/dev/null | tr -d '\r' |
      awk -F: '/^master_link_status:/ { print $2 }')" == "up" ]] && break
    sleep 1
  done
  rep "   старый primary: $(info_role "${PRIMARY_PORT}")"

  [[ "$(info_role "${PRIMARY_PORT}")" == "slave (link=up)" ]] || die "реплика не синхронизирована, failback запрещён"
  rcli "${REPLICA_PORT}" SET "failover:demo" "записано-на-6380" >/dev/null
  # Проверяем доставку конкретной записи до обратного переключения.
  for ((i = 1; i <= 45; i++)); do
    [[ "$(rcli "${PRIMARY_PORT}" GET "failover:demo" | tr -d '\r')" == "записано-на-6380" ]] && break
    sleep 1
  done
  [[ "$(rcli "${PRIMARY_PORT}" GET "failover:demo" | tr -d '\r')" == "записано-на-6380" ]] || die "контрольная запись не доставлена реплике"
  rep "   контрольный ключ доставлен старому primary до failback"

  # ---- 4. Управляемый обратный переход ----
  rep "4. SENTINEL FAILOVER mymaster в $(date -u +%H:%M:%SZ)"
  scli "${SENTINEL_PORTS[0]}" SENTINEL FAILOVER "${MASTER_NAME}" >/dev/null
  wait_sentinel_master "${SENTINEL_PORTS[0]}" "127.0.0.1:${PRIMARY_PORT}" 40 ||
    die "обратный переход не состоялся"
  for ((i = 1; i <= 45; i++)); do
    [[ "$(rcli "${REPLICA_PORT}" INFO replication 2>/dev/null | tr -d '\r' |
      awk -F: '/^master_link_status:/ { print $2 }')" == "up" ]] && break
    sleep 1
  done
  [[ "$(info_role "${REPLICA_PORT}")" == "slave (link=up)" ]] || die "реплика после failback не синхронизирована"
  rep "   master снова 127.0.0.1:${PRIMARY_PORT}; 6380: $(info_role "${REPLICA_PORT}")"

  # ---- 5. Итоги ----
  snapshot
  local d_err d_5xx d_se d_hit d_miss
  d_err="$(awk -v a="${e0}" -v b="${SN_E}" 'BEGIN { printf "%.0f", b - a }')"
  d_5xx="$(awk -v a="${x50}" -v b="${SN_5XX}" 'BEGIN { printf "%.0f", b - a }')"
  d_se="$(awk -v a="${se0}" -v b="${SN_SE}" 'BEGIN { printf "%.0f", b - a }')"
  d_hit="$(awk -v a="${h0}" -v b="${SN_H}" 'BEGIN { printf "%.0f", b - a }')"
  d_miss="$(awk -v a="${m0}" -v b="${SN_M}" 'BEGIN { printf "%.0f", b - a }')"

  [[ "${d_5xx}" == "0" ]] || die "за сценарий были HTTP 5xx: ${d_5xx}"
  [[ "${d_err}" -gt 0 ]] || die "ожидались ошибки кэша в окне failover, получено 0 — нагрузка не попала в окно отказа"
  # cache_set_errors в окне отказа ВОЗМОЖНЫ: после промаха ответ из
  # PostgreSQL всё равно возвращается, а запись в кэш падает — это
  # штатная деградация, не отказ. Поэтому здесь нет требования d_se == 0.
  rep "5. Метрики за весь сценарий: попаданий ${d_hit}, промахов ${d_miss}, ошибок чтения кэша ${d_err} (окно отказа), неудачных записей в кэш ${d_se} (там же, ожидаемы), HTTP 5xx ${d_5xx}"

  local demo
  demo="$(rcli "${PRIMARY_PORT}" GET "failover:demo" | tr -d '\r')"
  [[ "${demo}" == "записано-на-6380" ]] || die "контрольный ключ потерян при failback"
  rep "   GET failover:demo после failback: ${demo} — запись сохранена"

  # Финальная проверка: сервис здоров, кэш работает по-новому.
  wait_http_code "http://127.0.0.1:${APP_PORT}/healthz" 200 30 ||
    die "healthz не восстановился после failover"
  local code
  code="$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:${APP_PORT}/products/1")"
  [[ "${code}" == "200" ]] || die "GET /products/1 -> ${code} после failover"
  local num_slaves
  num_slaves="$(scli "${SENTINEL_PORTS[0]}" SENTINEL MASTER "${MASTER_NAME}" 2>/dev/null |
    paste - - | grep -o 'num-slaves[[:space:]]*[0-9]*' | grep -o '[0-9]*$' || echo '?')"
  rep "6. Проверки после failover: healthz 200, GET /products/1 -> 200, реплик у master'а: ${num_slaves}"
  rep "   итоговая топология: $(master_addr) — master, $(info_role "${PRIMARY_PORT}"), $(info_role "${REPLICA_PORT}")"

  ok "failover отработан: переключение, обслуживание без 5xx, возврат топологии"
  ok "отчёт сохранён: evidence/failover.txt"
}

main "$@"
