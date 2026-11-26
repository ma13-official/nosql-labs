#!/usr/bin/env bash
# Лабораторная 3. Redis — запуск всех этапов одной командой.
#
# Этапы:
#   01. Подготовка хоста: Redis, PostgreSQL, wrk, redis_exporter,
#       Prometheus, Grafana (без Docker).
#   02. Redis: primary + replica + три Sentinel, ACL, AOF+RDB, systemd.
#   03. PostgreSQL с учебным каталогом и FastAPI-сервис (cache-aside).
#   04. Мониторинг: три экземпляра redis_exporter, Prometheus, Grafana
#       с дашбордом «Лаба 3 — Redis и сервис кэширования».
#   05. Нагрузочное тестирование: холодный кэш, прогретый кэш, всплеск.
#   06. Отказ primary: аварийный failover Sentinel под нагрузкой и
#       восстановление исходной топологии.
#
# Скрипты идемпотентны по отдельности: любой этап можно перезапустить,
# не разбирая стенд. Полный прогон:
#
#   cp .env.example .env
#   sudo ./scripts/run_all.sh
#
# Логи этапов — в evidence/stage-NN-*.txt, сводные доказательства —
# в evidence/loadtest.txt и evidence/failover.txt.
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
  log "Лабораторная 3: Redis — прогон сценария"
  log "Корневой каталог: ${LAB_DIR}"

  run 01_bootstrap.sh   "1/6 Хост: Redis, PostgreSQL, wrk, экспортёры" "stage-01-bootstrap.txt"
  run 02_redis.sh       "2/6 Redis: primary, replica, три Sentinel"    "stage-02-redis.txt"
  run 03_app.sh         "3/6 PostgreSQL + FastAPI-сервис"              "stage-03-app.txt"
  run 04_monitoring.sh  "4/6 Мониторинг: Prometheus и Grafana"         "stage-04-monitoring.txt"
  run 05_loadtest.sh    "5/6 Нагрузочное тестирование"                "stage-05-loadtest.txt"
  run 06_failover.sh    "6/6 Failover Sentinel под нагрузкой"          "stage-06-failover.txt"

  log "=== Прогон завершён ==="
  log "Доказательства:"
  ls -1 "${EVIDENCE_DIR}" | sed 's/^/  evidence\//' || true
}

main "$@"
