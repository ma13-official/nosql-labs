#!/usr/bin/env bash
# Часть 3. Сбор данных: генератор событий магазина -> ClickHouse.
#
# Генератор (generator/events.py) пишет TSV в stdout, его напрямую читает
# clickhouse-client от имени writer (учётка с правом только INSERT).
# Перед загрузкой таблицы очищаются — этап идемпотентен.
#
# Версия скрипта: lab4-clickhouse (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
mkdir -p "${EVIDENCE_DIR}"

[[ -f "${GENERATOR_DIR}/events.py" ]] || die "не найден генератор ${GENERATOR_DIR}/events.py"

reset_tables() {
  log "Очистка таблиц перед загрузкой (этап идемпотентен)"
  chq "TRUNCATE TABLE IF EXISTS shop.events"
  chq "TRUNCATE TABLE IF EXISTS shop.sales_daily"
  chq "TRUNCATE TABLE IF EXISTS shop.funnel_daily"
  ok "shop.events, sales_daily, funnel_daily пусты"
}

load_events() {
  log "Генерация и загрузка: ${DATA_DAYS} дн. × ${SESSIONS_PER_DAY} сессий (seed ${DATA_SEED})"
  local started finished elapsed_ms
  started="$(date +%s%N)"

  # Поток: python3 -> clickhouse-client (INSERT ... FORMAT TSV). Заголовки и
  # комментарии в TSV не попадают: генератор пишет только строки.
  python3 "${GENERATOR_DIR}/events.py" \
      --days "${DATA_DAYS}" \
      --sessions-per-day "${SESSIONS_PER_DAY}" \
      --seed "${DATA_SEED}" \
      2> "${EVIDENCE_DIR}/generator.log" |
    wcli "INSERT INTO shop.events
            (event_time, event_type, session_id, user_id, product_id,
             category, device, channel, quantity, price, amount)
          FORMAT TSV"

  finished="$(date +%s%N)"
  elapsed_ms=$(( (finished - started) / 1000000 ))

  local rows
  rows="$(ch_num 'SELECT count() FROM shop.events')"
  [[ "${rows}" -gt 0 ]] || die "после загрузки shop.events пуста"

  ok "загружено ${rows} событий за $((elapsed_ms / 1000)) с ($((rows * 1000 / (elapsed_ms + 1))) строк/с)"
}

verify_consistency() {
  log "Сверка raw-таблицы и materialized view"
  local raw_revenue mv_revenue raw_sessions raw_total
  raw_revenue="$(chq "SELECT round(sum(amount), 2) FROM shop.events WHERE event_type = 'purchase'")"
  mv_revenue="$(chq "SELECT round(sum(revenue), 2) FROM shop.sales_daily")"
  [[ "${raw_revenue}" == "${mv_revenue}" ]] ||
    die "выручка в MV (${mv_revenue}) не совпадает с raw (${raw_revenue})"

  # uniq() — приближённый HLL-счётчик, поэтому сверяем не единым числом
  # uniqExact по всей таблице, а состоянием по каждому дню: в MV лежит ровно
  # тот же скетч, что построился бы по этому дню в raw-таблице.
  raw_sessions="$(chq "SELECT count() FROM (
      SELECT event_date, uniqMerge(sessions) AS u
      FROM shop.funnel_daily WHERE event_type = 'view' GROUP BY event_date
    ) m INNER JOIN (
      SELECT event_date, uniq(session_id) AS u
      FROM shop.events WHERE event_type = 'view' GROUP BY event_date
    ) r USING (event_date)
    WHERE m.u != r.u")"
  [[ "${raw_sessions}" == "0" ]] ||
    die "funnel_daily расходится с raw по ${raw_sessions} дн."

  raw_total="$(chq "SELECT uniq(session_id) FROM shop.events WHERE event_type = 'view'")"
  ok "sales_daily: выручка ${mv_revenue} = raw; funnel_daily: ${raw_total} сессий, расхождений по дням нет"
}

write_evidence() {
  log "Сводка по набору данных"
  local rows
  rows="$(ch_num 'SELECT count() FROM shop.events')"

  {
    echo "Набор данных лабораторной №4"
    echo "=============================="
    echo "seed: ${DATA_SEED}, дней: ${DATA_DAYS}, сессий/день: ${SESSIONS_PER_DAY}"
    echo "Строк в shop.events: ${rows}"
    echo
    echo "== Статистика генератора =="
    tail -1 "${EVIDENCE_DIR}/generator.log"
    echo
    echo "== События по типам =="
    chq "SELECT event_type, count() AS events, round(100 * count() / ${rows}, 2) AS pct,
                uniqExact(session_id) AS sessions
         FROM shop.events GROUP BY event_type
         ORDER BY events DESC FORMAT PrettyCompactMonoBlock"
    echo
    echo "== По дням =="
    chq "SELECT event_date,
                count() AS events,
                uniqExact(session_id) AS sessions,
                countIf(event_type = 'purchase') AS orders,
                round(sumIf(amount, event_type = 'purchase'), 2) AS revenue,
                round(100 * sumIf(amount, event_type = 'refund') /
                      nullIf(sumIf(amount, event_type = 'purchase'), 0), 2) AS refund_pct
         FROM shop.events GROUP BY event_date ORDER BY event_date FORMAT PrettyCompactMonoBlock"
    echo
    echo "== Категории =="
    chq "SELECT category,
                countIf(event_type = 'purchase') AS orders,
                round(sumIf(amount, event_type = 'purchase'), 2) AS revenue,
                round(avgIf(amount, event_type = 'purchase'), 2) AS avg_amount
         FROM shop.events GROUP BY category ORDER BY revenue DESC FORMAT PrettyCompactMonoBlock"
    echo
    # Сессия, которая дошла до покупки: видно всю цепочку воронки.
    local sample_session
    sample_session="$(chq "SELECT session_id FROM shop.events
        WHERE event_type = 'purchase' LIMIT 1")"
    echo "== Пример событий одной сессии (session_id = ${sample_session}) =="
    chq "SELECT event_time, event_type, product_id, category, quantity, amount
         FROM shop.events WHERE session_id = ${sample_session}
         ORDER BY event_time FORMAT PrettyCompactMonoBlock"
    echo
    echo "== Строки на диске (system.parts) =="
    chq "SELECT table, count() AS parts, sum(rows) AS rows,
                formatReadableSize(sum(data_compressed_bytes)) AS compressed,
                formatReadableSize(sum(data_uncompressed_bytes)) AS uncompressed
         FROM system.parts WHERE database = 'shop' AND active
         GROUP BY table ORDER BY table FORMAT PrettyCompactMonoBlock"
  } > "${EVIDENCE_DIR}/dataset.txt"

  ok "сводка сохранена в evidence/dataset.txt"
}

main() {
  reset_tables
  load_events
  verify_consistency
  write_evidence
  ok "Данные загружены и сверены с materialized view"
}

main "$@"
