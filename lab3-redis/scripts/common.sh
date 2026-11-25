#!/usr/bin/env bash
# Общие функции и переменные лабораторной работы №3 (Redis).
#
# Стенд: сервис кэширования каталога PostgreSQL в Redis на одном хосте.
# Redis: primary (6379) + replica (6380) + три Sentinel (26379-26381, кворум 2).
# Персистентность RDB + AOF, лимит памяти с политикой allkeys-lru, ACL-пользователи
# (default-пользователь отключён). Приложение: FastAPI, схема cache-aside.
# Мониторинг: redis_exporter -> Prometheus -> Grafana.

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
PROMETHEUS_VERSION="${PROMETHEUS_VERSION:-3.15.0}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.2.4}"
# Пусто — определить последнюю версию через GitHub API при установке.
REDIS_EXPORTER_VERSION="${REDIS_EXPORTER_VERSION:-}"

# ---------- учётные данные ----------
# default-пользователь Redis отключён во всех конфигурациях: доступ только
# через ACL-пользователей labadmin (администрирование) и app (приложение).
REDIS_ADMIN_USER="labadmin"
REDIS_ADMIN_PASSWORD="${REDIS_ADMIN_PASSWORD:-Lab_Redis_Admin_2026}"
REDIS_APP_USER="app"
REDIS_APP_PASSWORD="${REDIS_APP_PASSWORD:-Cach3_App_2026}"
SENTINEL_PASSWORD="${SENTINEL_PASSWORD:-Sentinel_Lab_2026}"
PG_USER="${PG_USER:-shop_app}"
PG_PASSWORD="${PG_PASSWORD:-Sh0p_Redis_Lab_2026}"
PG_DB="${PG_DB:-shop}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-Lab_Grafana_2026}"

# ---------- пути на стенде ----------
REDIS_USER="redis"
APP_USER="labapp"
REDIS_ETC="/etc/redis-lab3"
REDIS_VAR="/var/lib/redis-lab3"
REDIS_BIN="/usr/bin/redis-server"
REDIS_CLI="/usr/bin/redis-cli"
APP_HOME="/opt/lab3-redis/app"
APP_VENV="/opt/lab3-redis/venv"
APP_ENV_FILE="/etc/lab3-redis/app.env"
EXPORTER_DIR="/opt/redis-exporter"
EXPORTER_BIN="${EXPORTER_DIR}/redis_exporter"
CACHE_DIR="/var/cache/lab3"
EVIDENCE_DIR="${LAB_DIR}/evidence"

# ---------- топология и порты ----------
CLUSTER_NAME="lab3-redis"
MASTER_NAME="mymaster"
PRIMARY_PORT=6379
REPLICA_PORT=6380
SENTINEL_PORTS=(26379 26380 26381)
SENTINEL_QUORUM=2
APP_PORT=8000
PRIMARY_EXPORTER_PORT=9121
REPLICA_EXPORTER_PORT=9122
SENTINEL_EXPORTER_PORT=9123
PROMETHEUS_PORT=9090
GRAFANA_PORT=3000

# Каталог и параметры кэша (см. app/main.py и seed.py).
PRODUCT_COUNT=10000
CACHE_TTL_PRODUCT="${CACHE_TTL_PRODUCT:-300}"
CACHE_TTL_LIST="${CACHE_TTL_LIST:-60}"
REDIS_MAXMEMORY="${REDIS_MAXMEMORY:-256mb}"
REDIS_MAXMEMORY_POLICY="${REDIS_MAXMEMORY_POLICY:-allkeys-lru}"

# ---------- журнал и ошибки ----------
log()  { printf '\n\033[1;34m[%s] %s\033[0m\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok()   { printf '\033[1;32m  OK\033[0m   %s\n' "$*"; }
warn() { printf '\033[1;33m  WARN\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m  FAIL\033[0m %s\n' "$*" >&2; exit 1; }

require_root() {
  [[ "${EUID}" -eq 0 ]] || die "Скрипт нужно запускать от root (или через sudo)."
}

# ---------- доступ к Redis ----------
# rcli <порт> [аргументы...] — от имени администратора labadmin.
rcli() {
  local port="$1"; shift
  "${REDIS_CLI}" --user "${REDIS_ADMIN_USER}" --pass "${REDIS_ADMIN_PASSWORD}" \
    --no-auth-warning -p "${port}" "$@"
}

# acli <порт> [аргументы...] — от имени приложения app (права только на product:*).
acli() {
  local port="$1"; shift
  "${REDIS_CLI}" --user "${REDIS_APP_USER}" --pass "${REDIS_APP_PASSWORD}" \
    --no-auth-warning -p "${port}" "$@"
}

# scli <порт сентинела> [аргументы...] — Sentinel (requirepass, default-пользователь).
scli() {
  local port="$1"; shift
  "${REDIS_CLI}" -p "${port}" -a "${SENTINEL_PASSWORD}" --no-auth-warning "$@"
}

# ---------- ожидание готовности ----------
# wait_redis_up <порт> <попыток>
wait_redis_up() {
  local port="$1" attempts="${2:-30}" i pong
  for ((i = 1; i <= attempts; i++)); do
    pong="$(rcli "${port}" PING 2>/dev/null || true)"
    if [[ "${pong}" == "PONG" ]]; then
      ok "redis :${port} отвечает PONG"
      return 0
    fi
    sleep 1
  done
  return 1
}

# Ожидание, пока Sentinel объявит нужный адрес master'а:
# wait_sentinel_master <порт сентинела> <host:port> <попыток>
wait_sentinel_master() {
  local sport="$1" want="$2" attempts="${3:-30}" i addr
  for ((i = 1; i <= attempts; i++)); do
    addr="$(scli "${sport}" SENTINEL GET-MASTER-ADDR-BY-NAME "${MASTER_NAME}" 2>/dev/null |
      paste -sd: - || true)"
    if [[ "${addr}" == "${want}" ]]; then
      ok "Sentinel :${sport} видит master ${want}"
      return 0
    fi
    sleep 1
  done
  warn "Sentinel :${sport} видит master ${addr:-?} вместо ${want}"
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

# vm_ip — адрес хоста стенда для ссылок в отчёте.
vm_ip() { hostname -I | awk '{print $1}'; }

# app_metric <имя> [суффикс с подписью в скобках] — значение метрики
# приложения с /metrics (0, если метрики нет). Суффикс — часть имени сэмпла
# после имени метрики, включая скобки: '{result="hit"}'.
# Пример: app_metric cache_lookups_total '{result="hit"}'
# Значение float («3.0») — сравнивать и вычитать через awk, не в bash.
app_metric() {
  local name="$1" filter="${2:-}"
  curl -sS "http://127.0.0.1:${APP_PORT}/metrics" 2>/dev/null |
    awk -v n="${name}" -v f="${filter}" \
      '$1 == n f { print $2; found = 1 } END { if (!found) print 0 }' | head -1
}
