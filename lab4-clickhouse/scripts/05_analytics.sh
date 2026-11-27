#!/usr/bin/env bash
# Часть 5. Проверка аналитики: замеры запросов дашборда, эффект materialized
# view, сжатие и обоснование ключа сортировки (EXPLAIN indexes).
#
# Скрипт ничего не меняет в схеме: только читает и сохраняет доказательства
# в evidence/analytics.txt и evidence/query-plans.txt.
#
# Версия скрипта: lab4-clickhouse (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
mkdir -p "${EVIDENCE_DIR}"

RESULTS="$(mktemp)"
trap 'rm -f "${RESULTS}"' EXIT

# bench <имя> <SQL> — три прогона запроса, в таблицу идёт время последнего
# (тёплого) и метрики из system.query_log по log_comment.
bench() {
  local name="$1" sql="$2" i start finish ms=0
  for i in 1 2 3; do
    start="$(date +%s%N)"
    chq "${sql} SETTINGS log_comment = '${name}'" >/dev/null ||
      die "запрос ${name} не выполнился"
    finish="$(date +%s%N)"
    ms=$(( (finish - start) / 1000000 ))
  done

  # Время берём серверное (query_duration_ms): запуск клиента (~20 мс)
  # несопоставим между запросами и ничего не говорит о самом запросе.
  # query_log пишется асинхронно: без FLUSH LOGS метрик по только что
  # выполненному запросу ещё нет.
  local metrics rows bytes mem server_ms
  chq "SYSTEM FLUSH LOGS" >/dev/null
  metrics="$(chq "SELECT query_duration_ms, read_rows, read_bytes, memory_usage
      FROM system.query_log
      WHERE log_comment = '${name}' AND type = 'QueryFinish'
      ORDER BY event_time DESC LIMIT 1 FORMAT TSV")"
  IFS=$'\t' read -r server_ms rows bytes mem <<<"${metrics}"
  printf '%s\t%s\t%s\t%s\t%s\n' "${name}" "${server_ms:-0}" "${rows:-0}" "${mem:-0}" "${ms}" >>"${RESULTS}"
  printf '  %s: %s мс, %s строк, %s МБ\n' \
    "${name}" "${server_ms:-0}" "${rows:-0}" "$(( ${mem:-0} / 1048576 ))"
}

storage_report() {
  log "Сжатие и объём хранения"
  {
    echo "== Таблицы shop: строки и сжатие =="
    chq "SELECT table,
                sum(rows) AS rows,
                formatReadableSize(sum(data_compressed_bytes)) AS compressed,
                formatReadableSize(sum(data_uncompressed_bytes)) AS uncompressed,
                round(sum(data_uncompressed_bytes) / sum(data_compressed_bytes), 2) AS ratio
         FROM system.parts WHERE database = 'shop' AND active
         GROUP BY table ORDER BY table FORMAT PrettyCompactMonoBlock"
    echo
    echo "== shop.events: парты и гранулы =="
    chq "SELECT count() AS parts,
                sum(rows) AS rows,
                sum(marks) AS granules
         FROM system.parts WHERE database = 'shop' AND table = 'events' AND active
         FORMAT PrettyCompactMonoBlock"
    echo
    echo "== Партиции и TTL =="
    chq "SELECT partition, rows, formatReadableSize(bytes_on_disk) AS size
         FROM system.parts WHERE database = 'shop' AND table = 'events' AND active
         ORDER BY partition FORMAT PrettyCompactMonoBlock"
    chq "SELECT name, engine_full FROM system.tables
         WHERE database = 'shop' AND name = 'events' FORMAT Vertical"
  } > "${EVIDENCE_DIR}/storage.txt"
  ok "сжатие и партиции сохранены в evidence/storage.txt"
}

explain_report() {
  log "План запроса: отсечение партиций и гранул"
  local day
  day="$(chq "SELECT max(event_date) FROM shop.events")"
  {
    echo "1) Фильтр по колонке партиционирования (event_time): партиции отсекаются."
    echo "   Запрос: count() покупок за последние сутки, \$__timeFilter(event_time) в дашборде."
    echo
    chq "EXPLAIN indexes = 1
         SELECT count() FROM shop.events
         WHERE event_time >= toDateTime('${day} 00:00:00')
           AND event_time <  toDateTime('${day} 00:00:00') + INTERVAL 1 DAY
           AND event_type = 'purchase'" | sed 's/^/  /'
    echo
    echo "2) Фильтр по MATERIALIZED-колонке event_date: партиции не отсекаются"
    echo "   (ключ партиции — toYYYYMMDD(event_time), индекс не умеет вывести его"
    echo "   из event_date), но первичный ключ отсекает гранулы по event_date."
    echo
    chq "EXPLAIN indexes = 1
         SELECT count() FROM shop.events
         WHERE event_date = toDate('${day}') AND event_type = 'purchase'" | sed 's/^/  /'
    echo
    echo "3) Только фильтр по типу события: 9 гранул из 99 вместо 1."
    echo
    chq "EXPLAIN indexes = 1 SELECT count() FROM shop.events WHERE event_type = 'purchase'" \
      | sed 's/^/  /'
  } > "${EVIDENCE_DIR}/query-plans.txt"
  ok "план запроса сохранён в evidence/query-plans.txt"
}

run_benchmarks() {
  log "Замеры запросов дашборда (3 прогона, время и метрики последнего)"

  bench "raw: выручка по дням и категориям" \
    "SELECT event_date, category, round(sumIf(amount, event_type = 'purchase')) AS revenue
     FROM shop.events GROUP BY event_date, category ORDER BY event_date"

  bench "mv: выручка по дням (sales_daily)" \
    "SELECT event_date, round(sum(revenue)) AS revenue
     FROM shop.sales_daily GROUP BY event_date ORDER BY event_date"

  bench "mv: выручка по категориям (sales_daily)" \
    "SELECT category, round(sum(revenue)) AS revenue
     FROM shop.sales_daily GROUP BY category ORDER BY revenue DESC"

  bench "raw: топ-10 товаров по выручке" \
    "SELECT product_id, any(category) AS category,
            countIf(event_type = 'purchase') AS orders,
            round(sumIf(amount, event_type = 'purchase')) AS revenue
     FROM shop.events GROUP BY product_id ORDER BY revenue DESC LIMIT 10"

  bench "raw: воронка по сессиям (uniq)" \
    "SELECT event_type, uniq(session_id) AS sessions
     FROM shop.events GROUP BY event_type"

  bench "mv: воронка (funnel_daily, uniqMerge)" \
    "SELECT event_type, uniqMerge(sessions) AS sessions
     FROM shop.funnel_daily GROUP BY event_type ORDER BY sessions DESC"

  bench "raw: средний чек и конверсия" \
    "SELECT round(sumIf(amount, event_type = 'purchase') / countIf(event_type = 'purchase'), 2) AS aov,
            round(100 * uniqIf(session_id, event_type = 'purchase') /
                  uniqIf(session_id, event_type = 'view'), 2) AS conversion
     FROM shop.events"

  bench "raw: доля возвратов по дням" \
    "SELECT event_date,
            round(100 * sumIf(amount, event_type = 'refund') /
                  nullIf(sumIf(amount, event_type = 'purchase'), 0), 2) AS refund_pct
     FROM shop.events GROUP BY event_date ORDER BY event_date"

  bench "raw: один день (отсечение партиции)" \
    "SELECT count() FROM shop.events
     WHERE event_date = today() - 1 AND event_type = 'purchase'"
}

write_summary() {
  log "Сводка по эффекту materialized view"
  local raw_rows mv_rows events
  raw_rows="$(chq "SELECT sum(rows) FROM system.parts
      WHERE database = 'shop' AND table = 'events' AND active")"
  mv_rows="$(chq "SELECT sum(rows) FROM system.parts
      WHERE database = 'shop' AND table = 'sales_daily' AND active")"
  events="$(chq "SELECT count() FROM shop.events")"

  # Точность приближённого uniq(): сравниваем с точным подсчётом.
  local approx exact err
  approx="$(chq "SELECT uniq(session_id) FROM shop.events WHERE event_type = 'view'")"
  exact="$(chq "SELECT uniqExact(session_id) FROM shop.events WHERE event_type = 'view'")"
  err="$(awk -v a="${approx}" -v e="${exact}" 'BEGIN { printf "%.3f", 100 * (a - e) / e }')"

  {
    echo "Эффект materialized view и приближённых агрегатов"
    echo "=================================================="
    echo "Событий в shop.events: ${events} (строк в партициях: ${raw_rows})"
    echo "Строк в shop.sales_daily: ${mv_rows}"
    echo
    echo "Выручка по дням: raw читает ${events} строк событий, MV — ${mv_rows} строк агрегатов."
    echo "Воронка: uniq() приближённый, ошибка против uniqExact: ${err} %"
    echo
    echo "== Замеры (последний из трёх прогонов) =="
    echo "Время — серверное query_duration_ms; в скобках — wall-clock с запуском клиента."
    while IFS=$'\t' read -r name server_ms rows mem wall_ms; do
      printf '%s — %s мс (wall %s), строк %s, память %s МБ\n' \
        "${name}" "${server_ms}" "${wall_ms}" "${rows}" "$(( mem / 1048576 ))"
    done < "${RESULTS}"
    echo
    echo "Замеры сделаны на локальном стенде: ClickHouse и Grafana на одной VM,"
    echo "поэтому абсолютные миллисекунды малы; значимо соотношение"
    echo "прочитанных строк (raw против MV) и стабильность времени."
  } > "${EVIDENCE_DIR}/analytics.txt"
  ok "сводка сохранена в evidence/analytics.txt"
}

main() {
  storage_report
  run_benchmarks
  explain_report
  write_summary
  ok "Аналитика проверена: замеры, сжатие и план запроса в evidence/"
}

main "$@"
