#!/usr/bin/env bash
# Общие функции и переменные лабораторной работы №5 (Neo4j, антифрод).
#
# Стенд (одна VM, без Docker):
#   Neo4j 2026.10.0 Community  :7474 (HTTP + Query API), :7687 (Bolt)
#   exporter (свой, stdlib)    :9104  — метрики Neo4j и результаты нагрузочного теста
#   Prometheus 3.15.0          :9090
#   Grafana 13.2.4             :3000  — дашборд uid neo4j-lab5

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
NEO4J_VERSION="${NEO4J_VERSION:-2026.10.0}"
APOC_FILE="${APOC_FILE:-apoc-2026.10.0-core.jar}"
PROMETHEUS_VERSION="${PROMETHEUS_VERSION:-3.15.0}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.2.4}"

# ---------- учётные данные ----------
NEO4J_ADMIN_USER="neo4j"
NEO4J_ADMIN_PASSWORD="${NEO4J_ADMIN_PASSWORD:-Lab_Neo4j_Admin_2026}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-Lab_Grafana_2026}"

# ---------- пути на стенде ----------
NEO4J_USER="neo4j"
NEO4J_HOME="/opt/neo4j-lab5"
NEO4J_ETC="/etc/neo4j-lab5"
NEO4J_DATA="/var/lib/neo4j-lab5"
NEO4J_LOGS="/var/log/neo4j-lab5"
NEO4J_IMPORT="${NEO4J_DATA}/import"
NEO4J_PLUGINS="${NEO4J_HOME}/plugins"
CACHE_DIR="/var/cache/lab5"
EXPORTER_DIR="/opt/neo4j-exporter"
BENCH_PROM_DIR="/var/lib/lab5-bench"
APP_DIR="/opt/lab5-neo4j"
EVIDENCE_DIR="${LAB_DIR}/evidence"

# ---------- порты ----------
NEO4J_HTTP_PORT=7474
NEO4J_BOLT_PORT=7687
EXPORTER_PORT=9104
PROMETHEUS_PORT=9090
GRAFANA_PORT=3000
DATABASE="neo4j"

# ---------- параметры графа (генератор и антифрод) ----------
GEN_ACCOUNTS="${GEN_ACCOUNTS:-40000}"
GEN_RINGS="${GEN_RINGS:-150}"
GEN_SEED="${GEN_SEED:-2026}"

# ---------- журналирование ----------
if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'; C_INFO=$'\033[36m'; C_OK=$'\033[32m'; C_ERR=$'\033[31m'; C_HEAD=$'\033[1m'
else
  C_RESET=""; C_INFO=""; C_OK=""; C_ERR=""; C_HEAD=""
fi

log()  { printf '\n%s[%s]%s %s\n' "${C_INFO}" "$(date -u +%H:%M:%SZ)" "${C_RESET}" "$*"; }
head1(){ printf '%s%s%s\n' "${C_HEAD}" "$*" "${C_RESET}"; }
ok()   { printf '  %sOK%s   %s\n' "${C_OK}" "${C_RESET}" "$*"; }
die()  { printf '  %sFAIL%s %s\n' "${C_ERR}" "${C_RESET}" "$*" >&2; exit 1; }

require_root() {
  [[ ${EUID} -eq 0 ]] || die "запустите скрипт от root (sudo $0)"
}

# Ждем готовности Neo4j: HTTP-корень отвечает только после старта СУБД.
wait_neo4j() {
  local timeout="${1:-180}" i
  for ((i = 0; i < timeout; i++)); do
    if curl -sf "http://127.0.0.1:${NEO4J_HTTP_PORT}/" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# JSON-параметры передаются аргументами Python, без интерполяции в код.
export NEO4J_ADMIN_PASSWORD EVIDENCE_DIR GEN_ACCOUNTS GEN_RINGS GEN_SEED
cq() {
  local parameters="${2:-}"
  [[ -n "${parameters}" ]] || parameters='{}'
  python3 "${LAB_DIR}/app/client.py" "$1" "${parameters}"
}
cq_scalar() {
  cq "$@" | python3 -c 'import json,sys; print(next(iter(json.load(sys.stdin)[0].values())))'
}
warn() { printf '  WARN %s\n' "$*" >&2; }

# Рендер шаблона: __PLACEHOLDER__ -> переменная окружения.
render_template() {
  local src="$1" dst="$2"
  local content
  content="$(cat "${src}")"
  local name value
  while IFS= read -r name; do
    value="${!name:-}"
    content="${content//__${name}__/${value}}"
  done < <(grep -oE '__[A-Z0-9_]+__' "${src}" | sed 's/^__//; s/__$//' | sort -u)
  printf '%s\n' "${content}" > "${dst}"
}

# Ожидание метрики в Prometheus (панели дашборда должны быть непустыми).
prom_query() {
  curl -sf --get "http://127.0.0.1:${PROMETHEUS_PORT}/api/v1/query" \
    --data-urlencode "query=$1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["result"])'
}
