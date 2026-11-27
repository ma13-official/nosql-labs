#!/usr/bin/env bash
# Общие функции и переменные лабораторной работы №4 (ClickHouse).
#
# Стенд: система бизнес-аналитики интернет-магазина. Поток событий магазина
# (view / add_to_cart / checkout / purchase / refund) пишется в ClickHouse,
# агрегаты считаются materialized view, дашборд Grafana отвечает на вопросы
# о выручке, воронке и конверсии.
#
# ClickHouse: нативная установка официального LTS-бинарника (без Docker),
# systemd, доступ только с localhost. Пользователи: labadmin (администрирование),
# writer (только INSERT в shop.events), analytics (только SELECT, для Grafana).
# Мониторинг визуализации: Grafana + плагин grafana-clickhouse-datasource.

set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${LAB_DIR}/.env"

if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

# ---------- версии ----------
# LTS-канал packages.clickhouse.com; версия фиксируется, чтобы стенд
# разворачивался одинаково при повторном прогоне.
CLICKHOUSE_VERSION="${CLICKHOUSE_VERSION:-26.8.36.3}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.2.4}"
# Пусто — поставить последнюю версию плагина из каталога Grafana.
CLICKHOUSE_PLUGIN_VERSION="${CLICKHOUSE_PLUGIN_VERSION:-}"

# ---------- учётные данные ----------
# default-пользователь ClickHouse закрыт паролем и localhost-сетью: без явных
# учётных данных клиент получает AUTHENTICATION_FAILED.
CLICKHOUSE_ADMIN_USER="labadmin"
CLICKHOUSE_ADMIN_PASSWORD="${CLICKHOUSE_ADMIN_PASSWORD:-Lab_Click_Admin_2026}"
CLICKHOUSE_WRITER_USER="writer"
CLICKHOUSE_WRITER_PASSWORD="${CLICKHOUSE_WRITER_PASSWORD:-Lab_Click_Writer_2026}"
CLICKHOUSE_ANALYTICS_USER="analytics"
CLICKHOUSE_ANALYTICS_PASSWORD="${CLICKHOUSE_ANALYTICS_PASSWORD:-Lab_Click_Analytics_2026}"
DEFAULT_USER_LOCK_PASSWORD="${DEFAULT_USER_LOCK_PASSWORD:-Disabled_Default_2026}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-Lab_Grafana_2026}"

# ---------- пути на стенде ----------
CLICKHOUSE_ETC="/etc/clickhouse-server"
CLICKHOUSE_LIB="/var/lib/clickhouse"
CLICKHOUSE_LOG="/var/log/clickhouse-server"
CLICKHOUSE_BIN="/usr/bin/clickhouse"
GENERATOR_DIR="${LAB_DIR}/generator"
CACHE_DIR="/var/cache/lab4"
EVIDENCE_DIR="${LAB_DIR}/evidence"

# ---------- порты ----------
CLICKHOUSE_TCP_PORT=9000
CLICKHOUSE_HTTP_PORT=8123
CLICKHOUSE_MYSQL_PORT=9004
PROMETHEUS_PORT=9090
GRAFANA_PORT=3000

# ---------- предметная область ----------
CLICKHOUSE_DB="shop"
DATA_DAYS="${DATA_DAYS:-7}"
SESSIONS_PER_DAY="${SESSIONS_PER_DAY:-40000}"
DATA_SEED="${DATA_SEED:-2026}"
PRODUCT_COUNT=10000

# ---------- журнал и ошибки ----------
log()  { printf '\n\033[1;34m[%s] %s\033[0m\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok()   { printf '\033[1;32m  OK\033[0m   %s\n' "$*"; }
warn() { printf '\033[1;33m  WARN\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m  FAIL\033[0m %s\n' "$*" >&2; exit 1; }

require_root() {
  [[ "${EUID}" -eq 0 ]] || die "Скрипт нужно запускать от root (или через sudo)."
}

# ---------- доступ к ClickHouse ----------
# chq <SQL> — запрос от администратора labadmin (по TCP, localhost).
chq() {
  "${CLICKHOUSE_BIN}" client \
    --host 127.0.0.1 --port "${CLICKHOUSE_TCP_PORT}" \
    --user "${CLICKHOUSE_ADMIN_USER}" --password "${CLICKHOUSE_ADMIN_PASSWORD}" \
    --multiquery --query "$*"
}

# chq_file <файл> — выполнить SQL-файл от администратора.
chq_file() {
  "${CLICKHOUSE_BIN}" client \
    --host 127.0.0.1 --port "${CLICKHOUSE_TCP_PORT}" \
    --user "${CLICKHOUSE_ADMIN_USER}" --password "${CLICKHOUSE_ADMIN_PASSWORD}" \
    --multiquery < "$1"
}

# wcli <SQL> — writer: INSERT в shop.events (больше ничего).
# async_insert выключен явно: в ClickHouse 26 он включён по умолчанию, и
# одиночная вставка ждёт флаша до wait_for_async_insert_timeout (120 с).
wcli() {
  "${CLICKHOUSE_BIN}" client \
    --host 127.0.0.1 --port "${CLICKHOUSE_TCP_PORT}" \
    --user "${CLICKHOUSE_WRITER_USER}" --password "${CLICKHOUSE_WRITER_PASSWORD}" \
    --async_insert=0 --query "$*"
}

# acli <SQL> — analytics: только чтение (этой учёткой пользуется Grafana).
acli() {
  "${CLICKHOUSE_BIN}" client \
    --host 127.0.0.1 --port "${CLICKHOUSE_TCP_PORT}" \
    --user "${CLICKHOUSE_ANALYTICS_USER}" --password "${CLICKHOUSE_ANALYTICS_PASSWORD}" \
    --query "$*"
}

# ---------- ожидание готовности ----------
# wait_clickhouse <попыток> — сервер отвечает на SELECT 1.
wait_clickhouse() {
  local attempts="${1:-60}" i
  for ((i = 1; i <= attempts; i++)); do
    if [[ "$(chq 'SELECT 1' 2>/dev/null)" == "1" ]]; then
      ok "ClickHouse отвечает (SELECT 1)"
      return 0
    fi
    sleep 1
  done
  return 1
}

# wait_http_code <url> <код> <попыток> [аргументы curl...]
wait_http_code() {
  local url="$1" want="$2" attempts="$3"; shift 3
  local i code
  for ((i = 1; i <= attempts; i++)); do
    code="$(curl -sS -o /dev/null -w '%{http_code}' "$@" "${url}" 2>/dev/null || echo 000)"
    [[ "${code}" == "${want}" ]] && return 0
    sleep 2
  done
  return 1
}

# ch_http <путь> [curl-аргументы...] — запрос к HTTP-интерфейсу ClickHouse
# от analytics (тот же пользователь, что у Grafana).
ch_http() {
  local path="$1"; shift
  curl -fsS --user "${CLICKHOUSE_ANALYTICS_USER}:${CLICKHOUSE_ANALYTICS_PASSWORD}" \
    "http://127.0.0.1:${CLICKHOUSE_HTTP_PORT}${path}" "$@"
}

# vm_ip — адрес хоста стенда для ссылок в отчёте.
vm_ip() { hostname -I | awk '{print $1}'; }

# ch_num <SQL> — одно числовое значение из ClickHouse.
ch_num() { chq "$*" | tr -d '[:space:]'; }
