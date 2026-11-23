#!/usr/bin/env bash
# Общие функции и переменные лабораторной работы №2 (OpenSearch 3.8).
#
# Стенд: три узла OpenSearch на одном хосте (разные порты), hot-warm
# через атрибуты узлов (node.attr.temp) и аллокацию ISM.

set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${LAB_DIR}/.env"

if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

# ---------- версии и учётные данные ----------
OS_VERSION="${OS_VERSION:-3.8.0}"
OS_DASHBOARDS_VERSION="${OS_DASHBOARDS_VERSION:-3.8.0}"
PROMETHEUS_VERSION="${PROMETHEUS_VERSION:-3.15.0}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.2.4}"
PROM_EXPORTER_VERSION="${PROM_EXPORTER_VERSION:-3.8.0.0}"

# ВНИМАНИЕ: политика паролей OpenSearch (plugins.security.restapi.password_validation_regex)
# требует минимум 8 символов, заглавную и строчную буквы, цифру и ОДИН спецсимвол,
# а также запрещает пароли, содержащие имя пользователя. Поэтому:
#   * спецсимвол — подчёркивание (безопасно для URL, base64, YAML и shell);
#   * пароль admin не содержит подстроки "admin".
OS_ADMIN_USER="${OS_ADMIN_USER:-admin}"
OS_ADMIN_PASSWORD="${OS_ADMIN_PASSWORD:-Lab_Opensearch_2026}"
OS_WRITER_USER="${OS_WRITER_USER:-log_writer}"
OS_WRITER_PASSWORD="${OS_WRITER_PASSWORD:-Wr1ter_Lab_2026}"
OS_READER_USER="${OS_READER_USER:-log_reader}"
OS_READER_PASSWORD="${OS_READER_PASSWORD:-R3ader_Lab_2026}"
OS_METRICS_USER="${OS_METRICS_USER:-metrics_reader}"
OS_METRICS_PASSWORD="${OS_METRICS_PASSWORD:-M3trics_Lab_2026}"
OS_DASH_USER="${OS_DASH_USER:-dash_user}"
OS_DASH_PASSWORD="${OS_DASH_PASSWORD:-Dash_Access_2026}"
OS_OPERATOR_USER="${OS_OPERATOR_USER:-lab_operator}"
OS_OPERATOR_PASSWORD="${OS_OPERATOR_PASSWORD:-LabOperator_2026}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-Lab_Grafana_2026}"

# ---------- пути на стенде ----------
OS_USER="opensearch"
OS_HOME="/opt/opensearch"
OS_DASHBOARDS_HOME="/opt/opensearch-dashboards"
FLUENT_BIT_HOME="/opt/fluent-bit"
OS_CONF_ROOT="/etc/opensearch"
OS_DATA_ROOT="/var/lib/opensearch"
OS_LOG_ROOT="/var/log/opensearch"
OS_CA="${OS_CONF_ROOT}/certs/root-ca.pem"
OS_ADMIN_CERT="${OS_CONF_ROOT}/certs/admin.pem"
OS_ADMIN_KEY="${OS_CONF_ROOT}/certs/admin-key.pem"

# ---------- кластер ----------
CLUSTER_NAME="lab2-opensearch"
NODES=(node1 node2 node3)
HTTP_PORTS=(9200 9201 9202)
TRANSPORT_PORTS=(9300 9301 9302)
DASHBOARDS_PORT=5601
DASHBOARDS_PROXY_PORT=5610
NGINX_PORT=80
FLUENT_BIT_BIN="${FLUENT_BIT_HOME}/bin/fluent-bit"

# Интервал запуска задач ISM (в минутах). Настраивается в opensearch.yml
# параметром plugins.index_state_management.job_interval.
ISM_JOB_INTERVAL="${ISM_JOB_INTERVAL:-1}"

# ---------- журнал и ошибки ----------
log()  { printf '\n\033[1;34m[%s] %s\033[0m\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok()   { printf '\033[1;32m  OK\033[0m   %s\n' "$*"; }
warn() { printf '\033[1;33m  WARN\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m  FAIL\033[0m %s\n' "$*" >&2; exit 1; }

require_root() {
  [[ "${EUID}" -eq 0 ]] || die "Скрипт нужно запускать от root (или через sudo)."
}

# ---------- узлы ----------
# Индекс узла по имени: node_index node2 -> 1
node_index() {
  local i
  for i in "${!NODES[@]}"; do
    [[ "${NODES[$i]}" == "$1" ]] && { echo "${i}"; return 0; }
  done
  die "Неизвестный узел: $1"
}

node_http_port()      { echo "${HTTP_PORTS[$(node_index "$1")]}"; }
node_transport_port() { echo "${TRANSPORT_PORTS[$(node_index "$1")]}"; }

# Роли узла. В OpenSearch 3.8 ролей data_content/data_hot НЕТ:
# «горячие» и «тёплые» узлы различаются атрибутом node.attr.temp.
node_roles() {
  case "$1" in
    node1) echo "cluster_manager,data,ingest" ;;  # кластер-менеджер + hot
    node2) echo "data,ingest" ;;                  # hot
    node3) echo "data,ingest" ;;                  # warm
    *) die "Неизвестный узел: $1" ;;
  esac
}

node_temp() {
  case "$1" in
    node1|node2) echo "hot" ;;
    node3)       echo "warm" ;;
    *) die "Неизвестный узел: $1" ;;
  esac
}

admin_creds() { echo "${OS_ADMIN_USER}:${OS_ADMIN_PASSWORD}"; }

# ---------- HTTP-доступ к кластеру ----------
# os_curl <узел> <путь> [аргументы curl...]
os_curl() {
  local node="$1" path="$2"; shift 2
  curl -sS --cacert "${OS_CA}" "https://127.0.0.1:$(node_http_port "${node}")${path}" "$@"
}

# os_curl_auth <узел> <путь> <user:pass> [аргументы curl...]
os_curl_auth() {
  local node="$1" path="$2" creds="$3"; shift 3
  curl -sS --cacert "${OS_CA}" -u "${creds}" "https://127.0.0.1:$(node_http_port "${node}")${path}" "$@"
}

# os_api <METHOD> <PATH> [JSON-тело] — печатает HTTP-код.
# Тело ответа пишется в фиксированный файл OS_API_BODY_FILE: os_api вызывается
# в подстановке команды, поэтому переменные наружу не возвращаются, а файл — да.
OS_API_BODY_FILE="/tmp/os_api_body.json"
: > "${OS_API_BODY_FILE}"
os_api() {
  local method="$1" path="$2" body="${3:-}" code
  local args=(-sS --cacert "${OS_CA}" -u "$(admin_creds)" -X "${method}" \
              -H 'Content-Type: application/json' -o "${OS_API_BODY_FILE}" -w '%{http_code}')
  [[ -n "${body}" && "${body}" != "-" ]] && args+=(-d "${body}")
  code="$(curl "${args[@]}" "https://127.0.0.1:${HTTP_PORTS[0]}${path}" || echo 000)"
  echo "${code}"
}

# expect_status <подпись> <полученный код> [допустимые коды...] — по умолчанию 200/201.
# При несовпадении печатает тело ответа, чтобы была видна причина отказа.
expect_status() {
  local label="$1" got="$2"; shift 2
  local accepted=("$@") code
  [[ "${#accepted[@]}" -eq 0 ]] && accepted=(200 201)
  for code in "${accepted[@]}"; do
    if [[ "${got}" == "${code}" ]]; then
      ok "${label}: HTTP ${got}"
      return 0
    fi
  done
  if [[ -s "${OS_API_BODY_FILE}" ]]; then
    printf '  тело ответа: ' >&2
    head -c 600 "${OS_API_BODY_FILE}" >&2
    printf '\n' >&2
  fi
  die "${label}: ожидался HTTP ${accepted[*]}, получен ${got}"
}

# ---------- ожидание готовности ----------
wait_for_cluster() {
  local attempts="${1:-120}" i status
  for ((i = 1; i <= attempts; i++)); do
    status="$(os_curl node1 "/_cluster/health" -u "$(admin_creds)" 2>/dev/null |
      grep -o '"status"[: ]*"[a-z]*"' | cut -d'"' -f4 || true)"
    if [[ -n "${status}" ]]; then
      ok "кластер отвечает, status=${status}"
      return 0
    fi
    sleep 2
  done
  return 1
}

# Ожидание, пока в кластере будет нужное число узлов:
# wait_for_nodes <ожидаемое число> <попыток>
wait_for_nodes() {
  local want="$1" attempts="${2:-120}" i n
  for ((i = 1; i <= attempts; i++)); do
    n="$(os_curl node1 "/_cluster/health" -u "$(admin_creds)" 2>/dev/null |
      grep -o '"number_of_nodes"[: ]*[0-9]*' | grep -o '[0-9]*' || echo 0)"
    if [[ "${n}" == "${want}" ]]; then
      ok "в кластере ${want} узлов"
      return 0
    fi
    sleep 2
  done
  warn "в кластере ${n:-0} узлов вместо ${want}"
  return 1
}

# Ожидание состояния green: сразу после старта узлов реплики системных
# индексов размещаются не мгновенно, и health какое-то время yellow.
# wait_green <попыток>
wait_green() {
  local attempts="${1:-30}" i status
  for ((i = 1; i <= attempts; i++)); do
    status="$(os_curl node1 "/_cluster/health" -u "$(admin_creds)" 2>/dev/null |
      grep -o '"status"[: ]*"[a-z]*"' | cut -d'"' -f4 || true)"
    if [[ "${status}" == "green" ]]; then
      ok "кластер в состоянии green"
      return 0
    fi
    sleep 2
  done
  warn "кластер не стал green за $((attempts * 2)) с, последний статус: ${status:-?}"
  return 1
}

# Ожидание HTTP-кода на произвольном URL: wait_http_code <url> <код> <попыток> [curl-аргументы...]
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
