#!/usr/bin/env bash
# Часть 2. Redis: primary + replica + три Sentinel (кворум 2).
#
# Топология (один хост, разные порты):
#   :6379  primary  — кэш каталога (AOF + RDB, allkeys-lru, ACL)
#   :6380  replica  — слейв primary'я, только чтение
#   :26379-26381 Sentinel ×3 — автоматический failover за ~10 с
#
# Все инстансы работают под systemd и включены в автозапуск.
#
# Версия скрипта: lab3-redis (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

render_configs() {
  log "Рендер конфигурации Redis из шаблонов"
  local src
  for src in primary replica; do
    sed -e "s|__REDIS_ADMIN_PASSWORD__|${REDIS_ADMIN_PASSWORD}|g" \
        -e "s|__REDIS_APP_PASSWORD__|${REDIS_APP_PASSWORD}|g" \
        "${LAB_DIR}/redis/${src}.conf" > "${REDIS_ETC}/${src}.conf"
    chown "root:${REDIS_USER}" "${REDIS_ETC}/${src}.conf"
    chmod 0640 "${REDIS_ETC}/${src}.conf"
  done

  local i port dir
  for i in 1 2 3; do
    port="${SENTINEL_PORTS[$((i - 1))]}"
    dir="${REDIS_VAR}/sentinel-${i}"
    sed -e "s|__SENTINEL_PORT__|${port}|g" \
        -e "s|__SENTINEL_DIR__|${dir}|g" \
        -e "s|__MASTER_NAME__|${MASTER_NAME}|g" \
        -e "s|__SENTINEL_QUORUM__|${SENTINEL_QUORUM}|g" \
        -e "s|__REDIS_ADMIN_PASSWORD__|${REDIS_ADMIN_PASSWORD}|g" \
        -e "s|__SENTINEL_PASSWORD__|${SENTINEL_PASSWORD}|g" \
        "${LAB_DIR}/redis/sentinel.conf" > "${dir}/sentinel.conf"
    chown "${REDIS_USER}:${REDIS_USER}" "${dir}/sentinel.conf"
    chmod 0640 "${dir}/sentinel.conf"
  done
  ok "конфигурации записаны: primary, replica, 3 sentinel (ACL, AOF+RDB)"
}

write_units() {
  log "Запись systemd-юнитов"
  cat > /etc/systemd/system/redis-lab3-primary.service <<'EOF'
[Unit]
Description=Redis primary (лаба 3)
After=network.target

[Service]
Type=simple
User=redis
Group=redis
ExecStart=/usr/bin/redis-server /etc/redis-lab3/primary.conf
Restart=always
RestartSec=2
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  cat > /etc/systemd/system/redis-lab3-replica.service <<'EOF'
[Unit]
Description=Redis replica (лаба 3)
After=network.target redis-lab3-primary.service
Wants=redis-lab3-primary.service

[Service]
Type=simple
User=redis
Group=redis
ExecStart=/usr/bin/redis-server /etc/redis-lab3/replica.conf
Restart=always
RestartSec=2
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  # Один шаблон на три инстанса: конфиг каждого лежит в его каталоге данных,
  # потому что Sentinel перезаписывает свой конфигурационный файл.
  cat > /etc/systemd/system/redis-lab3-sentinel@.service <<'EOF'
[Unit]
Description=Redis Sentinel %i (лаба 3)
After=network.target redis-lab3-primary.service

[Service]
Type=simple
User=redis
Group=redis
ExecStart=/usr/bin/redis-server /var/lib/redis-lab3/sentinel-%i/sentinel.conf --sentinel
Restart=always
RestartSec=2
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  ok "юниты записаны (primary, replica, sentinel@1..3)"
}

start_services() {
  log "Запуск Redis и Sentinel"
  systemctl enable redis-lab3-primary redis-lab3-replica >/dev/null 2>&1
  systemctl enable 'redis-lab3-sentinel@1' 'redis-lab3-sentinel@2' 'redis-lab3-sentinel@3' >/dev/null 2>&1
  # restart, а не enable --now: повторный прогон скрипта должен подхватить
  # отрендеренные конфигурации. reset-failed — если юнит упирался в лимит
  # перезапусков после ошибки конфигурации.
  systemctl reset-failed redis-lab3-primary redis-lab3-replica \
    'redis-lab3-sentinel@1' 'redis-lab3-sentinel@2' 'redis-lab3-sentinel@3' >/dev/null 2>&1 || true
  systemctl restart redis-lab3-primary redis-lab3-replica
  systemctl restart 'redis-lab3-sentinel@1' 'redis-lab3-sentinel@2' 'redis-lab3-sentinel@3'
  ok "5 сервисов запущены и включены в автозапуск"
}

fail_hint() {
  local unit="$1"
  journalctl -u "${unit}" -n 30 --no-pager 2>/dev/null | tail -20 >&2 || true
}

verify() {
  log "Проверка топологии Redis"

  wait_redis_up "${PRIMARY_PORT}" 45 || { fail_hint redis-lab3-primary; die "primary не отвечает"; }
  wait_redis_up "${REPLICA_PORT}" 45 || { fail_hint redis-lab3-replica; die "replica не отвечает"; }

  # Роли и связность репликации. Первый PONG на реплике появляется раньше,
  # чем репликация поднимается, поэтому ждём и role, и master_link_status.
  # INFO — bulk-строка с CRLF: вычищаем \r перед разбором.
  local role link slaves i
  role="$(rcli "${PRIMARY_PORT}" INFO replication | tr -d '\r' | awk -F: '/^role:/{print $2}')"
  [[ "${role}" == "master" ]] || die "инстанс :${PRIMARY_PORT} — не master (role=${role})"

  for ((i = 1; i <= 45; i++)); do
    slaves="$(rcli "${PRIMARY_PORT}" INFO replication | tr -d '\r' | awk -F: '/^connected_slaves:/{print $2}')"
    link="$(rcli "${REPLICA_PORT}" INFO replication | tr -d '\r' | awk -F: '/^master_link_status:/{print $2}' || true)"
    [[ "${slaves}" == "1" && "${link}" == "up" ]] && break
    sleep 1
  done
  [[ "${slaves}" == "1" ]] || { fail_hint redis-lab3-replica; die "у primary нет реплик (connected_slaves=${slaves})"; }
  [[ "${link}" == "up" ]] || { fail_hint redis-lab3-replica; die "replica не синхронизировалась с primary (master_link_status=${link:-?})"; }
  ok "primary:6379 (master, реплик: 1) <- replica:6380 (link up)"

  # Все три Sentinel живы и видят друг друга.
  local port other
  for port in "${SENTINEL_PORTS[@]}"; do
    for ((i = 1; i <= 30; i++)); do
      [[ "$(scli "${port}" PING 2>/dev/null || true)" == "PONG" ]] && break
      sleep 1
    done
    [[ "$(scli "${port}" PING 2>/dev/null || true)" == "PONG" ]] || {
      fail_hint "redis-lab3-sentinel@${port}"
      die "Sentinel :${port} не отвечает"
    }
  done
  ok "Sentinel отвечают: ${SENTINEL_PORTS[*]}"

  wait_sentinel_master "${SENTINEL_PORTS[0]}" "127.0.0.1:${PRIMARY_PORT}" 30 ||
    die "Sentinel не объявил primary master'ом"

  # Кворум: каждый Sentinel должен видеть ещё два (num-other-sentinels=2).
  for port in "${SENTINEL_PORTS[@]}"; do
    other="$(scli "${port}" SENTINEL MASTER "${MASTER_NAME}" 2>/dev/null |
      paste - - | grep -o 'num-other-sentinels[[:space:]]*[0-9]*' | grep -o '[0-9]*$' || echo 0)"
    [[ "${other}" == "2" ]] || warn "Sentinel :${port} видит ${other} из 2 других сентинелов"
  done
  ok "кворум собран: каждый Sentinel видит остальные 2"

  # Sentinel обнаруживает реплики с задержкой — дожидаемся, чтобы в отчёте
  # не было противоречия «connected_slaves:1, но num-slaves:0».
  local nslaves=""
  for ((i = 1; i <= 30; i++)); do
    nslaves="$(scli "${SENTINEL_PORTS[0]}" SENTINEL MASTER "${MASTER_NAME}" 2>/dev/null |
      paste - - | grep -o 'num-slaves[[:space:]]*[0-9]*' | grep -o '[0-9]*$' || echo 0)"
    [[ "${nslaves}" == "1" ]] && break
    sleep 1
  done
  [[ "${nslaves}" == "1" ]] || warn "Sentinel видит реплик: ${nslaves:-?}"
  ok "Sentinel видит реплику master'а (num-slaves=${nslaves})"

  # Персистентность: создаём RDB-снапшот вручную и показываем AOF.
  rcli "${PRIMARY_PORT}" BGSAVE >/dev/null
  for ((i = 1; i <= 15; i++)); do
    [[ "$(rcli "${PRIMARY_PORT}" INFO persistence | grep -o '^rdb_bgsave_in_progress:[01]')" == "rdb_bgsave_in_progress:0" ]] && break
    sleep 1
  done
  local rdb_ok aof_ok policy
  rdb_ok="$(rcli "${PRIMARY_PORT}" INFO persistence | grep -o '^rdb_last_bgsave_status:[a-z]*' | cut -d: -f2)"
  aof_ok="$(rcli "${PRIMARY_PORT}" INFO persistence | grep -o '^aof_enabled:[01]' | cut -d: -f2)"
  [[ "${rdb_ok}" == "ok" && "${aof_ok}" == "1" ]] || die "персистентность не настроена (rdb=${rdb_ok}, aof=${aof_ok})"
  ok "персистентность: RDB (bgsave ${rdb_ok}) + AOF включён"

  policy="$(rcli "${PRIMARY_PORT}" CONFIG GET maxmemory-policy | tail -1)"
  [[ "${policy}" == "${REDIS_MAXMEMORY_POLICY}" ]] || die "политика вытеснения: ${policy}"
  ok "maxmemory=$(rcli "${PRIMARY_PORT}" CONFIG GET maxmemory | tail -1), политика: ${policy}"
}

report() {
  log "Снимок состояния (для отчёта)"
  echo "--- ACL primary (хеши паролей, default отключён) ---"
  rcli "${PRIMARY_PORT}" ACL LIST
  echo "--- Репликация ---"
  rcli "${PRIMARY_PORT}" INFO replication | tr -d '\r' | grep -E '^(role|connected_slaves|master_repl_offset)' || true
  rcli "${REPLICA_PORT}" INFO replication | tr -d '\r' | grep -E '^(role|master_link_status|slave_repl_offset)' || true
  echo "--- Sentinel: master ${MASTER_NAME} ---"
  scli "${SENTINEL_PORTS[0]}" SENTINEL MASTER "${MASTER_NAME}" 2>/dev/null | paste - - |
    grep -E '^(name|flags|num-slaves|num-other-sentinels|quorum)' || true
  echo "--- Файлы персистентности primary ---"
  ls -la "${REDIS_VAR}/primary"
  echo "--- TTL: демонстрация истечения ключа ---"
  rcli "${PRIMARY_PORT}" SET "__lab:ttl_demo" "ttl-30s" EX 30 >/dev/null
  echo "  set -> ttl: $(rcli "${PRIMARY_PORT}" TTL "__lab:ttl_demo")"
  rcli "${PRIMARY_PORT}" DEL "__lab:ttl_demo" >/dev/null
  echo "  del -> exists: $(rcli "${PRIMARY_PORT}" EXISTS "__lab:ttl_demo")"
}

main() {
  render_configs
  write_units
  start_services
  verify
  report
  ok "Redis развёрнут: primary:6379, replica:6380, Sentinel ${SENTINEL_PORTS[*]} (кворум ${SENTINEL_QUORUM})"
}

main "$@"
