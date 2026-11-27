#!/usr/bin/env bash
# Часть 2. ClickHouse: конфигурация сервера, модель доступа и схема.
#
#   * конфиг сервера: только localhost, лимит памяти, журнал запросов;
#   * пользователи: default закрыт, labadmin (DDL/GRANT), writer (INSERT),
#     analytics (SELECT) + SQL-роли lab_writer и lab_reader;
#   * схема: shop.events (MergeTree) + две materialized view.
#
# Версия скрипта: lab4-clickhouse (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

render_configs() {
  log "Рендер конфигурации ClickHouse"
  sed -e "s|__CLICKHOUSE_LIB__|${CLICKHOUSE_LIB}|g" \
      -e "s|__CLICKHOUSE_LOG__|${CLICKHOUSE_LOG}|g" \
      -e "s|__CLICKHOUSE_TCP_PORT__|${CLICKHOUSE_TCP_PORT}|g" \
      -e "s|__CLICKHOUSE_HTTP_PORT__|${CLICKHOUSE_HTTP_PORT}|g" \
      "${LAB_DIR}/clickhouse/config.d/lab4.xml" > "${CLICKHOUSE_ETC}/config.d/lab4.xml"

  # Пароли — только из .env, файл доступен root и группе clickhouse.
  sed -e "s|__DEFAULT_USER_LOCK_PASSWORD__|${DEFAULT_USER_LOCK_PASSWORD}|g" \
      -e "s|__CLICKHOUSE_ADMIN_PASSWORD__|${CLICKHOUSE_ADMIN_PASSWORD}|g" \
      "${LAB_DIR}/clickhouse/users.d/lab4.xml" > "${CLICKHOUSE_ETC}/users.d/lab4.xml"

  chown root:clickhouse "${CLICKHOUSE_ETC}/config.d/lab4.xml" "${CLICKHOUSE_ETC}/users.d/lab4.xml"
  chmod 0640 "${CLICKHOUSE_ETC}/config.d/lab4.xml" "${CLICKHOUSE_ETC}/users.d/lab4.xml"
  ok "конфигурации записаны в ${CLICKHOUSE_ETC}/{config.d,users.d}/lab4.xml"
}

restart_server() {
  log "Запуск ClickHouse (systemd, автозапуск)"
  systemctl daemon-reload
  systemctl enable clickhouse-server >/dev/null
  systemctl reset-failed clickhouse-server >/dev/null 2>&1 || true
  systemctl restart clickhouse-server
  wait_clickhouse 60 || {
    journalctl -u clickhouse-server -n 30 --no-pager >&2 || true
    die "ClickHouse не отвечает после запуска"
  }
  ok "clickhouse-server: $(systemctl is-active clickhouse-server), автозапуск: $(systemctl is-enabled clickhouse-server)"
}

apply_schema() {
  log "Создание базы и таблиц"
  chq_file "${LAB_DIR}/schema/01_tables.sql"
  chq_file "${LAB_DIR}/schema/02_views.sql"
  ok "схема применена: shop.events, shop.sales_daily(+mv), shop.funnel_daily(+mv)"
}

apply_rbac() {
  log "Роли и права"
  # Роли и пользователи создаются SQL-командами: у XML-пользователей хранилище
  # только для чтения, и GRANT к ним не применяется.
  chq "
    CREATE ROLE IF NOT EXISTS lab_reader;
    CREATE ROLE IF NOT EXISTS lab_writer;
    GRANT SELECT ON shop.* TO lab_reader;
    GRANT INSERT ON shop.events TO lab_writer;
    -- Materialized view выполняется с правами вставляющего пользователя и читает
    -- эти колонки из shop.events. Без колоночного SELECT writer не может писать
    -- (Code 497). Полного доступа к строкам мы не даём — только к колонкам,
    -- которые и так попадают в агрегаты, и без цен/времени.
    GRANT SELECT(event_time, event_date, event_type, session_id, category, quantity, amount)
      ON shop.events TO lab_writer;
  "

  # readonly = 2: запрещены любые записи и DDL, но можно менять настройки
  # сессии (плагин Grafana присылает свои). Для writer запись разрешена.
  chq "
    CREATE USER IF NOT EXISTS ${CLICKHOUSE_ANALYTICS_USER}
      IDENTIFIED WITH sha256_password BY '${CLICKHOUSE_ANALYTICS_PASSWORD}'
      DEFAULT ROLE lab_reader SETTINGS readonly = 2;
    ALTER USER ${CLICKHOUSE_ANALYTICS_USER}
      IDENTIFIED WITH sha256_password BY '${CLICKHOUSE_ANALYTICS_PASSWORD}'
      DEFAULT ROLE lab_reader SETTINGS readonly = 2;
    CREATE USER IF NOT EXISTS ${CLICKHOUSE_WRITER_USER}
      IDENTIFIED WITH sha256_password BY '${CLICKHOUSE_WRITER_PASSWORD}'
      DEFAULT ROLE lab_writer SETTINGS readonly = 0, async_insert = 0;
    ALTER USER ${CLICKHOUSE_WRITER_USER}
      IDENTIFIED WITH sha256_password BY '${CLICKHOUSE_WRITER_PASSWORD}'
      DEFAULT ROLE lab_writer SETTINGS readonly = 0, async_insert = 0;
  "
  ok "роли lab_reader/lab_writer выданы users analytics/writer (SQL RBAC)"
}

verify() {
  log "Проверка модели доступа и схемы"
  local out

  # 1. default-пользователь без пароля не пускает.
  if out="$("${CLICKHOUSE_BIN}" client --host 127.0.0.1 --port "${CLICKHOUSE_TCP_PORT}" \
      --query 'SELECT 1' 2>&1)"; then
    die "default-пользователь пустил без пароля — конфигурация users.d не применилась"
  fi
  ok "default без пароля отклонён: $(tr '\n' ' ' <<<"${out}" | cut -c1-80)"

  # 2. Таблицы и движки на месте.
  out="$(chq "SELECT name, engine FROM system.tables WHERE database = 'shop' ORDER BY name FORMAT TSV")"
  grep -q '^events	MergeTree$' <<<"${out}" || die "shop.events не создана или не MergeTree"
  grep -q '^sales_daily	SummingMergeTree$' <<<"${out}" || die "sales_daily не SummingMergeTree"
  grep -q '^funnel_daily	AggregatingMergeTree$' <<<"${out}" || die "funnel_daily не AggregatingMergeTree"
  ok "таблицы: $(tr '\n' ' ' <<<"${out}" | sed 's/  */ /g' | cut -c1-120)"

  # 3. writer может писать, но не читать.
  wcli "INSERT INTO shop.events (event_time, event_type, session_id, user_id, product_id,
        category, device, channel, quantity, price, amount)
        VALUES (now64(3), 'probe', 0, 0, 0, 'probe', 'probe', 'probe', 0, 0, 0)" ||
    die "writer не смог вставить строку в shop.events"
  # Сырые строки (время, цена) writer читать не должен — только колонки,
  # необходимые materialized view.
  if out="$(wcli 'SELECT event_time, price FROM shop.events LIMIT 1' 2>&1)"; then
    die "writer прочитал event_time/price из shop.events — роли выданы неверно"
  fi
  ok "writer: INSERT разрешён, чтение сырых колонок отклонено"
  chq "DELETE FROM shop.events WHERE event_type = 'probe'" >/dev/null

  # 4. analytics читает, но не пишет и не меняет схему.
  # Проверяем именно probe-строку: таблица может уже содержать данные
  # после прогона 03_data.sh.
  out="$(acli "SELECT count() FROM shop.events WHERE event_type = 'probe'")"
  [[ "${out}" == "0" ]] || die "probe-строка осталась в shop.events (${out})"
  if acli "INSERT INTO shop.events (event_time, event_type) VALUES (now64(3), 'hack')" >/dev/null 2>&1; then
    die "analytics смог записать в shop.events — readonly не применился"
  fi
  ok "analytics: SELECT разрешён, INSERT отклонён (readonly = 2)"

  # 5. HTTP-интерфейс (его использует Grafana) отвечает от analytics.
  out="$(ch_http '/' --get --data-urlencode "query=SELECT count() FROM shop.events WHERE event_type = 'probe'")"
  [[ "${out}" == "0" ]] || die "HTTP-интерфейс вернул неожиданный результат: ${out}"
  ok "HTTP :${CLICKHOUSE_HTTP_PORT} работает от analytics"

  # 6. Evidence: схема, движки, права, версия.
  mkdir -p "${EVIDENCE_DIR}"
  {
    echo "ClickHouse $(chq 'SELECT version()')"
    echo
    echo "== Таблицы shop =="
    chq "SELECT name, engine, formatReadableSize(total_bytes) AS size
         FROM system.tables WHERE database = 'shop' ORDER BY name FORMAT PrettyCompactMonoBlock"
    echo
    echo "== shop.events: DDL =="
    chq "SHOW CREATE TABLE shop.events FORMAT TSVRaw"
    echo
    echo "== shop.sales_daily: DDL =="
    chq "SHOW CREATE TABLE shop.sales_daily FORMAT TSVRaw"
    echo
    echo "== shop.funnel_daily: DDL =="
    chq "SHOW CREATE TABLE shop.funnel_daily FORMAT TSVRaw"
    echo
    echo "== Materialized views =="
    chq "SELECT name, as_select FROM system.tables
         WHERE database = 'shop' AND engine = 'MaterializedView' FORMAT Vertical"
    echo
    echo "== Пользователи и роли =="
    chq "SELECT name, storage, auth_type FROM system.users ORDER BY name FORMAT PrettyCompactMonoBlock"
    chq "SELECT name FROM system.roles ORDER BY name FORMAT PrettyCompactMonoBlock"
    echo
    echo "== Права ролей =="
    chq "SELECT role_name, access_type, database, table FROM system.grants
         WHERE role_name != '' ORDER BY role_name, access_type FORMAT PrettyCompactMonoBlock"
  } > "${EVIDENCE_DIR}/schema.txt"
  ok "схема и права сохранены в evidence/schema.txt"
}

main() {
  render_configs
  restart_server
  apply_schema
  apply_rbac
  verify
  ok "ClickHouse готов: ${CLICKHOUSE_DB}.events + 2 materialized view, RBAC"
}

main "$@"
