#!/usr/bin/env bash
# Часть 4. Нагрузочный тест учебной базы.
# Запускает несколько параллельных mongosh-процессов и показывает, как нагрузка
# отражается на графиках Prometheus/Grafana.
# Использование: LOAD_SECONDS=120 LOAD_WORKERS=4 ./07_loadtest.sh [--keep]

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_mongosh

LOAD_SECONDS="${LOAD_SECONDS:-120}"
LOAD_WORKERS="${LOAD_WORKERS:-4}"
KEEP="${1:-}"

log "Нагрузка: ${LOAD_WORKERS} процесса(ов), ${LOAD_SECONDS} секунд"
START_TS="$(date +%s)"
PIDS=()
for worker in $(seq 1 "${LOAD_WORKERS}"); do
  LOAD_SECONDS="${LOAD_SECONDS}" LOAD_WORKER="${worker}" \
    mongosh "${MONGO_URI}" --quiet --file "${LAB_DIR}/mongosh/load.js" \
    > "/tmp/lab1-load-${worker}.json" 2>&1 &
  PIDS+=("$!")
done

for pid in "${PIDS[@]}"; do
  wait "${pid}" || die "Процесс нагрузки завершился с ошибкой"
done

ELAPSED=$(( $(date +%s) - START_TS ))
log "Нагрузка завершена за ${ELAPSED}s. Результаты:"
cat /tmp/lab1-load-*.json

if [[ "${KEEP}" != "--keep" ]]; then
  log "Удаление синтетических документов"
  mongo_admin --eval '
    const shop = db.getSiblingDB("study_shop");
    const logs = db.getSiblingDB("study_logs");
    printjson({
      removed_orders: shop.orders.deleteMany({ synthetic: true }).deletedCount,
      removed_events: logs.events.deleteMany({ synthetic: true }).deletedCount,
    });
  '
fi

ok "Нагрузочный тест завершён"
