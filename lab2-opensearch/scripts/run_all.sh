#!/usr/bin/env bash
# Лабораторная 2. OpenSearch 3.8 — запуск всех этапов одной командой.
#
# Сценарий:
#   01. Подготовка хоста: OpenSearch, Dashboards, nginx, Fluent Bit,
#       Prometheus, Grafana, jq, утилиты.
#   02. TLS: собственный CA, сертификаты admin и узлов, хеши пользователей.
#   03. Кластер из трёх узлов (hot/hot/warm) + ISM job_interval.
#   04. RBAC: роли и пользователи, проверка фактических прав запросами.
#   06. nginx: учебная страница и JSON-логи доступа.
#   08. Шаблон индекса, data stream `logs`, ISM-политика hot → warm → delete.
#   07. Fluent Bit: доставка JSON-логов в data stream от имени log_writer.
#   05. OpenSearch Dashboards за nginx с TLS и импорт saved objects.
#   09. Мониторинг: prometheus-exporter, Prometheus, Grafana с дашбордом.
#   10. Трафик и наблюдение за ISM (ротация, переезд, удаление).
#
# Порядок важен: 08 создаёт data stream до того, как 07 начнёт в него писать,
# а 05 импортирует дашборд, которому нужен data view на logs*.
#
# Скрипты идемпотентны по отдельности: любой этап можно перезапустить,
# не разбирая стенд. Долгий сценарий удаления индексов включается отдельно:
#   WAIT_DELETE=1 sudo ./scripts/10_traffic.sh 6000 700

set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="${LAB_DIR}/scripts"

log()  { printf '\n[ %s ] %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }

run() {
  local script="$1" label="$2"
  log "=== ${label} ==="
  if [[ ! -f "${SCRIPT_DIR}/${script}" ]]; then
    warn "скрипт ${script} не найден — пропускаю этап"
    return 0
  fi
  if ! bash "${SCRIPT_DIR}/${script}"; then
    warn "этап ${script} завершён с ненулевым кодом (смотри вывод выше)"
  fi
}

main() {
  log "Лабораторная 2: OpenSearch 3.8 — прогон сценария"
  log "Корневой каталог: ${LAB_DIR}"

  run 01_bootstrap.sh   "1/10 Хост: пакеты и дистрибутивы"
  run 02_certs.sh       "2/10 TLS: CA, сертификаты, хеши пользователей"
  run 03_cluster.sh     "3/10 Кластер OpenSearch (3 узла, hot/hot/warm)"
  run 04_roles_users.sh "4/10 RBAC: роли и пользователи"
  run 06_nginx.sh       "5/10 nginx: страница и JSON-логи"
  run 08_index_mgmt.sh  "6/10 Шаблон, data stream logs, ISM-политика"
  run 07_fluentbit.sh   "7/10 Fluent Bit: доставка логов"
  run 05_dashboards.sh  "8/10 OpenSearch Dashboards (TLS через nginx)"
  run 09_monitoring.sh  "9/10 Мониторинг: Prometheus и Grafana"
  run 10_traffic.sh     "10/10 Трафик и проверка ISM"

  log "=== Прогон завершён ==="
}

main "$@"
