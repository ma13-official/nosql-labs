#!/usr/bin/env bash
# Часть 1. Управление сервисом MongoDB и проверка доступности.
# Использование: ./02_service.sh start|stop|restart|status|ping

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

ACTION="${1:-status}"

service_status() {
  local active enabled version ping
  active="$(systemctl is-active mongod 2>/dev/null || true)"
  enabled="$(systemctl is-enabled mongod 2>/dev/null || true)"
  version="$(mongod --version 2>/dev/null | head -1 || echo 'not installed')"

  if ping="$(mongosh "${MONGO_URI}" --quiet --eval 'JSON.stringify(db.runCommand({ping:1}))' 2>&1)"; then
    :
  else
    ping="недоступен"
  fi

  printf 'systemd:   active=%s enabled=%s\n' "${active}" "${enabled}"
  printf 'version:   %s\n' "${version}"
  printf 'ping:      %s\n' "${ping}"

  [[ "${active}" == "active" && "${enabled}" == "enabled" ]] || return 1
}

case "${ACTION}" in
  start)
    log "Запуск mongod"
    systemctl start mongod
    wait_for_mongo 30 || die "mongod не отвечает после запуска"
    ok "mongod запущен"
    service_status
    ;;
  stop)
    log "Остановка mongod"
    systemctl stop mongod
    systemctl is-active --quiet mongod && die "mongod всё ещё активен" || true
    ok "mongod остановлен"
    ;;
  restart)
    log "Перезапуск mongod"
    systemctl restart mongod
    wait_for_mongo 30 || die "mongod не отвечает после перезапуска"
    ok "mongod перезапущен"
    service_status
    ;;
  status)
    service_status
    ;;
  ping)
    mongosh "${MONGO_URI}" --quiet --eval '
      const s = db.serverStatus();
      printjson({
        ok: 1,
        version: s.version,
        uptime_seconds: s.uptime,
        connections_current: s.connections.current,
        opcounters: s.opcounters,
      });
    '
    ;;
  *)
    die "Неизвестное действие: ${ACTION}. Доступно: start|stop|restart|status|ping"
    ;;
esac
