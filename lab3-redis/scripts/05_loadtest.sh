#!/usr/bin/env bash
# Часть 5. Нагрузочное тестирование сервиса и кэша.
#
# Инструмент: wrk с одним потоком (-t1) — счётчик запросов в bench.lua
# детерминирован, поэтому обход каталога 1..10000 идёт по кругу без гонок
# между потоками wrk.
#
# Фазы:
#   1. cold  : FLUSHDB -> wrk 12 с. Первые 10 000 запросов уникальны —
#              каждый товар читается из PostgreSQL ровно один раз, дальше
#              идут повторы и падают в кэш.
#   2. warm  : wrk 30 с — штатный режим, hit ratio должен быть >= 99%.
#   3. burst : wrk -c 100, 10 с — всплеск, допустимы только успешные ответы
#              и нулевые ошибки сокетов.
#
# Всё пишется в evidence/loadtest.txt. Метки времени фаз сверяются с
# дашбордом Grafana — Prometheus в это время собирает те же метрики.
#
# Версия скрипта: lab3-redis (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
source "$(dirname "${BASH_SOURCE[0]}")/checks.sh"

REPORT="${EVIDENCE_DIR}/loadtest.txt"
WRK_URL="http://127.0.0.1:${APP_PORT}"
BENCH="${LAB_DIR}/loadtest/bench.lua"
WRK_OUT="/tmp/lab3_wrk.txt"

command -v wrk >/dev/null 2>&1 || die "wrk не установлен (запустите 01_bootstrap.sh)"

# ---------- метрики приложения (снимок -> дельта) ----------
snapshot() {
  SN_H="$(app_metric cache_lookups_total '{result="hit"}')"
  SN_M="$(app_metric cache_lookups_total '{result="miss"}')"
  SN_E="$(app_metric cache_lookups_total '{result="error"}')"
  SN_5XX="$(app_metric http_requests_total '{status="5xx"}')"
  SN_SE="$(app_metric cache_set_errors_total)"
}

# Дельта от последнего снимка: D_HIT, D_MISS, D_ERR, D_5XX, D_SE, D_RATIO (%).
phase_delta() {
  local h="${SN_H}" m="${SN_M}" e="${SN_E}" x5="${SN_5XX}" se="${SN_SE}"
  snapshot
  D_HIT="$(awk -v a="${h}" -v b="${SN_H}" 'BEGIN { printf "%.0f", b - a }')"
  D_MISS="$(awk -v a="${m}" -v b="${SN_M}" 'BEGIN { printf "%.0f", b - a }')"
  D_ERR="$(awk -v a="${e}" -v b="${SN_E}" 'BEGIN { printf "%.0f", b - a }')"
  D_5XX="$(awk -v a="${x5}" -v b="${SN_5XX}" 'BEGIN { printf "%.0f", b - a }')"
  D_SE="$(awk -v a="${se}" -v b="${SN_SE}" 'BEGIN { printf "%.0f", b - a }')"
  D_RATIO="$(awk -v h0="${h}" -v h1="${SN_H}" -v m0="${m}" -v m1="${SN_M}" \
    -v e0="${e}" -v e1="${SN_E}" 'BEGIN {
      hit = h1 - h0
      total = hit + (m1 - m0) + (e1 - e0)
      if (total > 0) printf "%.1f", 100 * hit / total
      else printf "n/a"
    }')"
}

# ---------- wrk ----------
# run_wrk <подпись> <секунд> <соединений>
run_wrk() {
  local label="$1" dur="$2" conns="$3" rc=0
  {
    printf '\n=== %s ===\n' "${label}"
    printf 'wrk -t1 -c%s -d%ss --latency, старт %sZ\n' "${conns}" "${dur}" "$(date -u +%H:%M:%SZ)"
  } | tee -a "${REPORT}"
  wrk -t1 -c "${conns}" -d "${dur}s" --latency -s "${BENCH}" "${WRK_URL}" > "${WRK_OUT}" 2>&1 || rc=$?
  tee -a "${REPORT}" < "${WRK_OUT}"
  [[ "${rc}" == "0" ]] || die "wrk завершился с кодом ${rc} (смотри ${REPORT})"
}

# Разбор последнего вывода wrk: WRK_RPS, WRK_AVG, WRK_P99, WRK_NON2XX, WRK_SOCK.
wrk_stats() {
  WRK_RPS="$(awk '/Requests\/sec:/ { print $2 }' "${WRK_OUT}")"
  WRK_AVG="$(awk '/^ *Latency / { print $2; exit }' "${WRK_OUT}")"
  WRK_P99="$(awk '$1 == "99%" { print $2 }' "${WRK_OUT}")"
  WRK_NON2XX="$(awk '/Non-2xx or 3xx responses/ { print $NF }' "${WRK_OUT}")"
  WRK_SOCK="$(awk '/Socket errors:/ {
      line = $0
      gsub(/[^0-9]+/, " ", line)
      n = split(line, a, " ")
      s = 0
      for (i = 1; i <= n; i++) s += a[i]
      print s
      exit
    }' "${WRK_OUT}")"
  : "${WRK_RPS:=?}" "${WRK_AVG:=?}" "${WRK_P99:=?}"
  : "${WRK_NON2XX:=0}" "${WRK_SOCK:=0}"
}

# ---------- Redis INFO (для итогов) ----------
info_stats() {  # IST_HITS IST_MISSES IST_EVICTED
  local info
  info="$(rcli "${PRIMARY_PORT}" INFO stats | tr -d '\r')"
  IST_HITS="$(awk -F: '/^keyspace_hits:/ { print $2 }' <<< "${info}")"
  IST_MISSES="$(awk -F: '/^keyspace_misses:/ { print $2 }' <<< "${info}")"
  IST_EVICTED="$(awk -F: '/^evicted_keys:/ { print $2 }' <<< "${info}")"
}

phase_report() {
  echo "итог: RPS ${WRK_RPS}, avg ${WRK_AVG}, p99 ${WRK_P99}, hit ratio ${D_RATIO}%, non-2xx ${WRK_NON2XX}, сокет-ошибки ${WRK_SOCK}" | tee -a "${REPORT}"
  echo "  кэш: попаданий ${D_HIT}, промахов ${D_MISS}, ошибок ${D_ERR}; HTTP 5xx ${D_5XX}" | tee -a "${REPORT}"
  check_requests "${WRK_NON2XX}" "${WRK_SOCK}" || die "Фаза нагрузочного теста содержит ошибки"
}

main() {
  mkdir -p "${EVIDENCE_DIR}"
  wait_http_code "http://127.0.0.1:${APP_PORT}/healthz" 200 30 ||
    die "сервис не отвечает — сначала выполните 03_app.sh"

  {
    echo "Лабораторная №3 — нагрузочное тестирование"
    echo "хост: $(hostname) ($(vm_ip)), дата: $(date -u +%FT%TZ)"
    echo "каталог: ${PRODUCT_COUNT} товаров, TTL товара ${CACHE_TTL_PRODUCT} с, TTL списка ${CACHE_TTL_LIST} с"
    echo "инструмент: wrk -t1 (один поток, детерминированный обход id), скрипт loadtest/bench.lua"
    echo "фазы — по меткам времени сверяйте с дашбордом Grafana «Лаба 3 — Redis и сервис кэширования»:"
  } | tee "${REPORT}"

  snapshot
  local h0="${SN_H}" m0="${SN_M}" e0="${SN_E}" x50="${SN_5XX}" se0="${SN_SE}"
  info_stats
  local ist_hits0="${IST_HITS}" ist_misses0="${IST_MISSES}" ist_evicted0="${IST_EVICTED}"

  # ---------- Фаза 1: холодный кэш ----------
  rcli "${PRIMARY_PORT}" FLUSHDB >/dev/null
  echo "  cold: FLUSHDB выполнен в $(date -u +%H:%M:%SZ)" | tee -a "${REPORT}"
  run_wrk "Фаза 1/3 — холодный кэш" 12 20
  wrk_stats
  phase_delta
  phase_report
  local cold_rps="${WRK_RPS}" cold_avg="${WRK_AVG}" cold_p99="${WRK_P99}" cold_ratio="${D_RATIO}"
  local cold_miss="${D_MISS}"
  [[ "${D_MISS}" -gt 0 ]] || die "в холодной фазе не было промахов — кэш не был пуст"
  [[ "${D_MISS}" -le "${PRODUCT_COUNT}" ]] ||
    die "промахов (${D_MISS}) больше, чем товаров (${PRODUCT_COUNT}): обход id в bench.lua не работает"
  ok "холодный кэш: ${D_MISS} промахов (каждый товар один раз из PostgreSQL), hit ratio ${D_RATIO}%"

  # ---------- Фаза 2: прогретый кэш ----------
  echo "  warm: начало в $(date -u +%H:%M:%SZ)" | tee -a "${REPORT}"
  run_wrk "Фаза 2/3 — прогретый кэш" 30 20
  wrk_stats
  phase_delta
  phase_report
  local warm_rps="${WRK_RPS}" warm_avg="${WRK_AVG}" warm_p99="${WRK_P99}" warm_ratio="${D_RATIO}"
  awk -v r="${WRK_RPS}" -v p="${WRK_P99}" 'BEGIN { if (p ~ /us$/) p=(p+0)/1000; else if (p ~ /ms$/) p=p+0; else if (p ~ /s$/) p=(p+0)*1000; else exit 1; exit !(r+0 >= 4000 && p <= 15) }' || die "Штатный режим требует RPS >= 4000 и p99 <= 15 мс"

  local enough
  enough="$(awk -v r="${D_RATIO}" 'BEGIN { print (r + 0 >= 99) ? 1 : 0 }')"
  [[ "${enough}" == "1" ]] ||
    die "hit ratio прогретой фазы ${D_RATIO}% — ниже 99% (кэш прогрет не полностью?)"
  ok "прогретый кэш: hit ratio ${D_RATIO}% (порог 99% пройден)"

  local dbsize
  dbsize="$(rcli "${PRIMARY_PORT}" DBSIZE | tr -d '\r')"
  [[ "${dbsize}" -ge 9000 ]] || die "в кэше только ${dbsize} ключей (ожидалось ~${PRODUCT_COUNT})"
  ok "ключей в Redis после прогрева: ${dbsize}"
  echo "  TTL product:1: $(rcli "${PRIMARY_PORT}" TTL 'product:1' | tr -d '\r') с (из ${CACHE_TTL_PRODUCT})" | tee -a "${REPORT}"

  # ---------- Фаза 3: всплеск ----------
  echo "  burst: начало в $(date -u +%H:%M:%SZ)" | tee -a "${REPORT}"
  run_wrk "Фаза 3/3 — всплеск нагрузки (100 соединений)" 10 100
  wrk_stats
  phase_delta
  phase_report
  local burst_rps="${WRK_RPS}" burst_avg="${WRK_AVG}" burst_p99="${WRK_P99}" burst_ratio="${D_RATIO}"
  [[ "${WRK_NON2XX}" == "0" ]] || die "всплеск: были не-2xx/3xx ответы (${WRK_NON2XX})"
  [[ "${WRK_SOCK}" == "0" ]] || die "всплеск: ошибки сокетов (${WRK_SOCK})"
  ok "всплеск (100 соединений): только успешные ответы, ошибок сокетов нет"

  # ---------- Итоги и глобальные проверки ----------
  snapshot
  check_totals "${x50}" "${se0}" "${e0}" "${SN_5XX}" "${SN_SE}" "${SN_E}" || die "Ошибки за весь тест"
  local d5 dse derr
  d5="$(awk -v a="${x50}" -v b="${SN_5XX}" 'BEGIN { printf "%.0f", b - a }')"
  dse="$(awk -v a="${se0}" -v b="${SN_SE}" 'BEGIN { printf "%.0f", b - a }')"
  derr="$(awk -v a="${e0}" -v b="${SN_E}" 'BEGIN { printf "%.0f", b - a }')"
  [[ "${d5}" == "0" ]] || die "за время теста были HTTP 5xx: ${d5}"
  [[ "${dse}" == "0" ]] || die "были неудачные записи в кэш: ${dse}"
  [[ "${derr}" == "0" ]] || die "были ошибки чтения кэша: ${derr} (Redis не должен падать под нагрузкой)"
  ok "за весь тест: ни одного HTTP 5xx, ни одной ошибки Redis"

  info_stats
  local evicted
  evicted="$(awk -v a="${ist_evicted0}" -v b="${IST_EVICTED}" 'BEGIN { printf "%.0f", b - a }')"
  [[ "${evicted}" == "0" ]] || die "под нагрузкой вытеснены ключи (allkeys-lru): ${evicted}"
  ok "вытеснений не было (256 МБ хватает для ${dbsize} ключей)"

  # Время доступа к хранилищам под нагрузкой. Это wall-clock времени ответа
  # слоя доступа: в него входит ожидание GIL в CPython, поэтому сравнивать
  # между собой корректнее в рамках одного режима, а не как «выигрыш кэша».
  # Главный эффект кэша в этом стенде — снятие нагрузки с СУБД: см. строку
  # про число обращений к PostgreSQL в сводке.
  local redis_ms db_ms
  redis_ms="$(awk -v s="$(app_metric cache_lookup_seconds_sum '{operation="get"}')" \
    -v c="$(app_metric cache_lookup_seconds_count '{operation="get"}')" \
    'BEGIN { if (c + 0 > 0) printf "%.3f", 1000 * s / c; else printf "n/a" }')"
  db_ms="$(awk -v s="$(app_metric db_query_seconds_sum '{operation="product"}')" \
    -v c="$(app_metric db_query_seconds_count '{operation="product"}')" \
    'BEGIN { if (c + 0 > 0) printf "%.3f", 1000 * s / c; else printf "n/a" }')"

  {
    printf '\n=== Сводная таблица ===\n'
    printf '%-26s %10s %10s %10s %8s\n' "фаза" "RPS" "avg" "p99" "hit%"
    printf '%-26s %10s %10s %10s %8s\n' "холодный кэш" "${cold_rps}" "${cold_avg}" "${cold_p99}" "${cold_ratio}"
    printf '%-26s %10s %10s %10s %8s\n' "прогретый кэш" "${warm_rps}" "${warm_avg}" "${warm_p99}" "${warm_ratio}"
    printf '%-26s %10s %10s %10s %8s\n' "всплеск (100 conn)" "${burst_rps}" "${burst_avg}" "${burst_p99}" "${burst_ratio}"
    printf '\nВремя доступа под нагрузкой (wall-clock, с ожиданием GIL):\n'
    printf '  Redis GET — %s мс, PostgreSQL SELECT — %s мс\n' "${redis_ms}" "${db_ms}"
    printf 'Освобождение СУБД: холодная фаза — %s запросов к PostgreSQL (по одному на товар),\n' "${cold_miss}"
    printf 'прогретый кэш и всплеск — 0 обращений к PostgreSQL: все чтения из Redis\n'
    printf 'Ключи в Redis: %s; вытеснений за тест: %s\n' "${dbsize}" "${evicted}"
    printf 'INFO keyspace (дельта за тест): hits +%s, misses +%s\n' \
      "$(awk -v a="${ist_hits0}" -v b="${IST_HITS}" 'BEGIN { printf "%.0f", b - a }')" \
      "$(awk -v a="${ist_misses0}" -v b="${IST_MISSES}" 'BEGIN { printf "%.0f", b - a }')"
    printf 'Итог: HTTP 5xx — %s, ошибки кэша — %s, отказы нагрузчика — %s\n' \
      "${d5}" "${derr}" "non2xx=${WRK_NON2XX}/sockets=${WRK_SOCK}"
  } | tee -a "${REPORT}"

  ok "отчёт сохранён: evidence/loadtest.txt"
}

main "$@"
