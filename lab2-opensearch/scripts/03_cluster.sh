#!/usr/bin/env bash
# Часть 1. Развёртывание hot-warm кластера OpenSearch 3.8 из трёх узлов
# с TLS на транспортном и REST уровнях. Все узлы работают на одном хосте
# с разными портами, каждый узел — отдельная systemd-юнит.
#
# Раскладка узлов:
#   node1  9200/9300  cluster_manager, data, ingest   node.attr.temp=hot
#   node2  9201/9301  data, ingest                    node.attr.temp=hot
#   node3  9202/9302  data, ingest                    node.attr.temp=warm
#
# В OpenSearch 3.8 ролей data_content/data_hot НЕ существует: уровни
# hot/warm различаются атрибутом node.attr.temp, а переезд индексов
# на тёплый узел выполняет действие allocation в ISM-политике.
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

JVM_HEAP="${JVM_HEAP:-1g}"

write_node_config() {
  local cn="$1"
  cat > "${OS_CONF_ROOT}/${cn}/opensearch.yml" <<EOF
# Сгенерировано lab2-opensearch/scripts/03_cluster.sh
cluster.name: ${CLUSTER_NAME}
node.name: ${cn}
node.roles: [ $(node_roles "${cn}") ]
node.attr.temp: $(node_temp "${cn}")

network.host: 127.0.0.1
http.port: $(node_http_port "${cn}")
transport.port: $(node_transport_port "${cn}")

discovery.seed_hosts:
$(printf '  - "127.0.0.1:%s"\n' "${TRANSPORT_PORTS[@]}")
cluster.initial_cluster_manager_nodes:
  - "${NODES[0]}"

# ---------- TLS: REST ----------
plugins.security.ssl.http.enabled: true
plugins.security.ssl.http.pemcert_filepath: ${OS_CONF_ROOT}/${cn}/${cn}-cert.pem
plugins.security.ssl.http.pemkey_filepath: ${OS_CONF_ROOT}/${cn}/${cn}-key.pem
plugins.security.ssl.http.pemtrustedcas_filepath: ${OS_CONF_ROOT}/${cn}/root-ca.pem
plugins.security.ssl.http.clientauth_mode: OPTIONAL

# ---------- TLS: транспорт ----------
plugins.security.ssl.transport.enabled: true
plugins.security.ssl.transport.pemcert_filepath: ${OS_CONF_ROOT}/${cn}/${cn}-cert.pem
plugins.security.ssl.transport.pemkey_filepath: ${OS_CONF_ROOT}/${cn}/${cn}-key.pem
plugins.security.ssl.transport.pemtrustedcas_filepath: ${OS_CONF_ROOT}/${cn}/root-ca.pem
# Узлы соединяются по IP (127.0.0.1), поэтому проверка имени хоста
# для транспорта отключена: сертификаты проверяются по цепочке до CA.
plugins.security.ssl.transport.enforce_hostname_verification: false

# ---------- security ----------
# Узел принимает только сертификаты узлов кластера: список DN должен
# содержать ВСЕ узлы, иначе транспортное рукопожатие отклоняется.
plugins.security.nodes_dn:
$(printf '  - "CN=%s,OU=OpenSearch,O=Lab2,C=RU"\n' "${NODES[@]}")
plugins.security.authcz.admin_dn:
  - "CN=admin,OU=OpenSearch,O=Lab2,C=RU"
# В OpenSearch 3.8 имя настройки без подчёркиваний: allow_default_init_securityindex
plugins.security.allow_default_init_securityindex: true
# Кто имеет право пользоваться Security REST API. Со стороны роли нужно ещё
# действие security_rest_api_access (или «*»), но одной роли недостаточно:
# имя роли должно быть в этом списке, иначе ответ 403 — так устроена защита
# от случайного самоповышения прав.
plugins.security.restapi.roles_enabled: ["all_access", "security_rest_api_access", "lab_admin"]

# ---------- ISM ----------
# Интервал запуска задач Index State Management (в минутах). По умолчанию 5,
# для лабораторной ставим ${ISM_JOB_INTERVAL} — иначе ротация и удаление
# индексов проверяются слишком редко.
plugins.index_state_management.job_interval: ${ISM_JOB_INTERVAL}

path.data: ${OS_DATA_ROOT}/${cn}
path.logs: ${OS_LOG_ROOT}/${cn}
EOF
}

write_units() {
  log "Создание systemd-юнитов узлов"
  cat > /etc/systemd/system/opensearch@.service <<EOF
[Unit]
Description=OpenSearch node %i (лабораторная №2)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${OS_USER}
Group=${OS_USER}
Environment=OPENSEARCH_PATH_CONF=${OS_CONF_ROOT}/%i
WorkingDirectory=${OS_LOG_ROOT}/%i
ExecStart=${OS_HOME}/bin/opensearch
LimitNOFILE=65535
LimitNPROC=4096
TimeoutStartSec=900
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  local cn
  for cn in "${NODES[@]}"; do
    systemctl enable "opensearch@${cn}" >/dev/null
  done
  ok "юниты opensearch@node1..3 включены в автозапуск"
}

prepare_dirs() {
  local cn
  for cn in "${NODES[@]}"; do
    install -d -m 0755 "${OS_CONF_ROOT}/${cn}"
    install -d -m 0750 -o "${OS_USER}" -g "${OS_USER}" "${OS_DATA_ROOT}/${cn}" "${OS_LOG_ROOT}/${cn}"
    # Конфигурация безопасности из дистрибутива (roles.yml, roles_mapping.yml,
    # action_groups.yml, tenants.yml, nodes_dn.yml, allowlist.yml, auditconfig.yml).
    if [[ ! -f "${OS_CONF_ROOT}/${cn}/opensearch-security/roles_mapping.yml" ]]; then
      cp -a "${OS_HOME}/config/opensearch-security" "${OS_CONF_ROOT}/${cn}/opensearch-security"
    fi
    # OPENSEARCH_PATH_CONF указывает на каталог узла, поэтому в нём должны
    # лежать все файлы конфигурации JVM и логирования из дистрибутива.
    cp -a "${OS_HOME}/config/jvm.options" "${OS_CONF_ROOT}/${cn}/jvm.options"
    # Относительные пути JVM (gc.log, heap dump) заменяем на абсолютные:
    # рабочий каталог узла принадлежит пользователю opensearch.
    sed -i \
      -e "s|file=logs/gc.log|file=${OS_LOG_ROOT}/${cn}/gc.log|" \
      -e "s|-XX:ErrorFile=logs/hs_err_pid%p.log|-XX:ErrorFile=${OS_LOG_ROOT}/${cn}/hs_err_pid%p.log|" \
      -e "s|-XX:HeapDumpPath=data|-XX:HeapDumpPath=${OS_DATA_ROOT}/${cn}|" \
      "${OS_CONF_ROOT}/${cn}/jvm.options"
    cp -a "${OS_HOME}/config/log4j2.properties" "${OS_CONF_ROOT}/${cn}/log4j2.properties"
    install -d -m 0750 -o "${OS_USER}" -g "${OS_USER}" "${OS_CONF_ROOT}/${cn}/jvm.options.d"
    printf -- "-Xms%s\n-Xmx%s\n" "${JVM_HEAP}" "${JVM_HEAP}" \
      > "${OS_CONF_ROOT}/${cn}/jvm.options.d/heap.options"
    chown "${OS_USER}:${OS_USER}" "${OS_CONF_ROOT}/${cn}/jvm.options.d/heap.options"
    # Хранилище защищённых настроек (secure settings) — по одному на узел.
    rm -f "${OS_CONF_ROOT}/${cn}/opensearch.keystore.tmp"
    if [[ ! -f "${OS_CONF_ROOT}/${cn}/opensearch.keystore" ]]; then
      runuser -u "${OS_USER}" -- env OPENSEARCH_PATH_CONF="${OS_CONF_ROOT}/${cn}" \
        "${OS_HOME}/bin/opensearch-keystore" create </dev/null >/dev/null 2>&1 \
        || die "не удалось создать keystore для ${cn}"
    fi
    chown "${OS_USER}:${OS_USER}" "${OS_CONF_ROOT}/${cn}/opensearch.keystore"
  done
  # Полный сброс стенда (по требованию): RESET_CLUSTER=1 sudo ./scripts/03_cluster.sh
  if [[ "${RESET_CLUSTER:-0}" == "1" ]]; then
    log "RESET_CLUSTER=1 — очистка данных и логов узлов"
    for cn in "${NODES[@]}"; do
      rm -rf "${OS_DATA_ROOT:?}/${cn}"/* "${OS_LOG_ROOT:?}/${cn}"/*
    done
  fi
  chown -R "${OS_USER}:${OS_USER}" "${OS_CONF_ROOT}" "${OS_DATA_ROOT}" "${OS_LOG_ROOT}"
}

start_cluster() {
  log "Запуск узлов кластера"
  local cn
  for cn in "${NODES[@]}"; do
    systemctl restart "opensearch@${cn}"
    sleep 5
  done
  if ! wait_for_cluster 150; then
    for cn in "${NODES[@]}"; do
      echo "----- journalctl opensearch@${cn} -----"
      journalctl -u "opensearch@${cn}" -n 40 --no-pager 2>/dev/null | tail -25
    done
    die "кластер не поднялся"
  fi
  wait_for_nodes "${#NODES[@]}" 60 || die "в кластер вошли не все узлы"
}

report() {
  log "Состояние кластера"
  os_curl_auth node1 "/_cluster/health?pretty" "$(admin_creds)" | jq -c '{cluster_name, status, number_of_nodes, active_shards}'
  echo "--- узлы (роли) ---"
  os_curl_auth node1 "/_cat/nodes?v&h=name,node.role,heap.max,ram.current,version" "$(admin_creds)"
  echo "--- уровни hot/warm (node.attr.temp) ---"
  os_curl_auth node1 "/_cat/nodeattrs?v&h=node,attr,value&s=node" "$(admin_creds)" | grep -v shard_indexing_pressure
  echo "--- аллокация шардов ---"
  os_curl_auth node1 "/_cat/allocation?v&h=node,shards,disk.indices" "$(admin_creds)"
  local state
  state="$(os_curl_auth node1 "/_cluster/health" "$(admin_creds)" | jq -r .status)"
  [[ "${state}" == "green" ]] || warn "состояние кластера ${state}: не все реплики размещены"
}

main() {
  prepare_dirs
  local cn
  for cn in "${NODES[@]}"; do
    write_node_config "${cn}"
  done
  ok "конфигурация opensearch.yml записана для ${NODES[*]}"
  write_units
  start_cluster
  wait_green 45 || true
  report
  ok "Кластер ${CLUSTER_NAME} развёрнут (3 узла, hot: node1+node2, warm: node3)"
}

main "$@"
