#!/usr/bin/env bash
# Лабораторная 4. ClickHouse — запуск всех этапов одной командой.
#
# Этапы:
#   01. Подготовка хоста: ClickHouse LTS и Grafana (нативно, без Docker).
#   02. ClickHouse: конфиг сервера, роли/пользователи, схема и materialized view.
#   03. Данные: генератор событий магазина -> загрузка в shop.events.
#   04. Grafana: плагин ClickHouse, источник analytics, дашборд.
#   05. Аналитика: замеры запросов, сжатие, план запроса.
#
# Скрипты идемпотентны по отдельности: любой этап можно перезапустить,
# не разбирая стенд. Полный прогон:
#
#   cp .env.example .env
#   sudo ./scripts/run_all.sh
#
# Логи этапов — в evidence/stage-NN-*.txt, сводные доказательства —
# в evidence/dataset.txt, analytics.txt, storage.txt, query-plans.txt.
# При сбое любого этапа прогон останавливается с кодом 1.

set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="${LAB_DIR}/scripts"
EVIDENCE_DIR="${LAB_DIR}/evidence"

log()  { printf '\n[ %s ] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }

run() {
  local script="$1" label="$2" logfile="$3" rc=0
  log "=== ${label} ==="
  if [[ ! -f "${SCRIPT_DIR}/${script}" ]]; then
    warn "скрипт ${script} не найден"
    return 1
  fi
  mkdir -p "${EVIDENCE_DIR}"
  # pipefail: код этапа сохраняется сквозь tee.
  bash "${SCRIPT_DIR}/${script}" 2>&1 | tee "${EVIDENCE_DIR}/${logfile}" || rc=$?
  if [[ "${rc}" != "0" ]]; then
    warn "этап ${script} завершился с кодом ${rc} — лог: evidence/${logfile}"
    exit 1
  fi
}

main() {
  log "Лабораторная 4: ClickHouse — аналитика интернет-магазина"
  log "Корневой каталог: ${LAB_DIR}"

  run 01_bootstrap.sh  "1/5 Хост: ClickHouse LTS и Grafana"          "stage-01-bootstrap.txt"
  run 02_clickhouse.sh "2/5 ClickHouse: схема, MV, роли и доступы"   "stage-02-clickhouse.txt"
  run 03_data.sh       "3/5 Данные: генератор и загрузка событий"    "stage-03-data.txt"
  run 04_grafana.sh    "4/5 Grafana: источник ClickHouse и дашборд"  "stage-04-grafana.txt"
  run 05_analytics.sh  "5/5 Аналитика: замеры, сжатие, план запроса" "stage-05-analytics.txt"

  log "=== Прогон завершён ==="
  log "Доказательства:"
  ls -1 "${EVIDENCE_DIR}" | sed 's/^/  evidence\//' || true
}

main "$@"
