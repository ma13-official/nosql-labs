#!/usr/bin/env bash
# Часть 1. TLS: собственный CA, admin-сертификат и сертификаты узлов.
# Сертификаты используются и для REST (HTTPS), и для транспорта между узлами.
#
# Имена файлов в /etc/opensearch/certs:
#   root-ca.pem / root-ca-key.pem   — корневой CA
#   admin.pem  / admin-key.pem      — администратор (securityadmin + REST)
#   node1.pem / node1-key.pem       — сертификат узла (CN=node1, SAN: localhost, 127.0.0.1, IP узла)
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

CERT_DIR="${OS_CONF_ROOT}/certs"
VM_IP="$(hostname -I | awk '{print $1}')"

# Ключи OpenSearch ожидает в формате PKCS#8 (PEM, без шифрования).
gen_key() {
  local path="$1" tmp
  tmp="${path}.tmp"
  openssl genrsa -out "${tmp}" 2048 2>/dev/null
  openssl pkcs8 -inform PEM -outform PEM -in "${tmp}" -topk8 -nocrypt -v1 PBE-SHA1-3DES -out "${path}" 2>/dev/null
  rm -f "${tmp}"
  chmod 0640 "${path}"
}

gen_ca() {
  log "Создание собственного Certificate Authority"
  install -d -m 0750 "${CERT_DIR}"
  if [[ -s "${CERT_DIR}/root-ca.pem" ]]; then
    ok "CA уже существует: ${CERT_DIR}/root-ca.pem"
    return 0
  fi
  openssl genrsa -out "${CERT_DIR}/root-ca-key.pem" 2048 2>/dev/null
  chmod 0600 "${CERT_DIR}/root-ca-key.pem"
  openssl req -new -x509 -sha256 -key "${CERT_DIR}/root-ca-key.pem" \
    -subj "/C=RU/O=Lab2/OU=OpenSearch/CN=opensearch-lab2-root" \
    -out "${CERT_DIR}/root-ca.pem" -days 730 \
    -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>/dev/null
  ok "CA создан (730 дней)"
}

# Подпись сертификата выпускающим CA.
sign_csr() {
  local cn="$1" days="$2" out="$3" san="${4:-}"
  local ext="${CERT_DIR}/${cn}.ext"
  if [[ -n "${san}" ]]; then
    printf 'subjectAltName=%s\n' "${san}" > "${ext}"
  else
    printf 'basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth,clientAuth\n' > "${ext}"
  fi
  openssl x509 -req -in "${CERT_DIR}/${cn}.csr" -CA "${CERT_DIR}/root-ca.pem" \
    -CAkey "${CERT_DIR}/root-ca-key.pem" -CAcreateserial -sha256 \
    -out "${out}" -days "${days}" -extfile "${ext}" 2>/dev/null
  rm -f "${ext}" "${CERT_DIR}/${cn}.csr"
}

gen_admin_cert() {
  log "Создание admin-сертификата (securityadmin + REST-аутентификация)"
  if [[ -s "${CERT_DIR}/admin.pem" ]]; then
    ok "admin-сертификат уже существует"
    return 0
  fi
  gen_key "${CERT_DIR}/admin-key.pem"
  openssl req -new -key "${CERT_DIR}/admin-key.pem" \
    -subj "/C=RU/O=Lab2/OU=OpenSearch/CN=admin" -out "${CERT_DIR}/admin.csr" 2>/dev/null
  sign_csr admin 730 "${CERT_DIR}/admin.pem"
  ok "admin DN: $(openssl x509 -subject -nameopt RFC2253 -noout -in "${CERT_DIR}/admin.pem" | sed 's/^subject=//')"
}

gen_node_certs() {
  log "Создание сертификатов узлов (SAN: localhost, 127.0.0.1, ${VM_IP})"
  local cn san
  for cn in "${NODES[@]}"; do
    if [[ -s "${CERT_DIR}/${cn}.pem" ]]; then
      ok "${cn}: сертификат уже существует"
      continue
    fi
    gen_key "${CERT_DIR}/${cn}-key.pem"
    openssl req -new -key "${CERT_DIR}/${cn}-key.pem" \
      -subj "/C=RU/O=Lab2/OU=OpenSearch/CN=${cn}" -out "${CERT_DIR}/${cn}.csr" 2>/dev/null
    san="DNS:localhost,DNS:${cn},DNS:opensearch-lab2,IP:127.0.0.1,IP:${VM_IP}"
    sign_csr "${cn}" 730 "${CERT_DIR}/${cn}.pem" "${san}"
    ok "${cn}: $(openssl x509 -subject -nameopt RFC2253 -noout -in "${CERT_DIR}/${cn}.pem" | sed 's/^subject=//')"
  done
}

distribute_to_nodes() {
  log "Копирование сертификатов в конфигурацию узлов и служебных сервисов"
  local cn
  for cn in "${NODES[@]}"; do
    install -m 0644 "${CERT_DIR}/${cn}.pem"     "${OS_CONF_ROOT}/${cn}/${cn}-cert.pem"
    install -m 0644 "${CERT_DIR}/${cn}-key.pem" "${OS_CONF_ROOT}/${cn}/${cn}-key.pem"
    install -m 0644 "${CERT_DIR}/root-ca.pem"   "${OS_CONF_ROOT}/${cn}/root-ca.pem"
  done
  # nginx (TLS-терминация для Dashboards) и Prometheus
  install -d -m 0755 /etc/nginx/certs /etc/prometheus/certs
  install -m 0644 "${CERT_DIR}/root-ca.pem" /etc/nginx/certs/opensearch-lab2-ca.crt
  install -m 0644 "${CERT_DIR}/root-ca.pem" /etc/prometheus/certs/root-ca.pem
  # TLS-терминация Dashboards: сертификат узла node1 (SAN 127.0.0.1/localhost).
  # Admin-сертификат здесь не годится — у него нет SAN для адреса сервера.
  install -m 0644 "${CERT_DIR}/${NODES[0]}.pem"     /etc/nginx/certs/dashboards.pem
  install -m 0640 "${CERT_DIR}/${NODES[0]}-key.pem" /etc/nginx/certs/dashboards-key.pem
  chown -R "${OS_USER}:${OS_USER}" "${OS_CONF_ROOT}"
  chown root:adm /etc/nginx/certs/dashboards.pem /etc/nginx/certs/dashboards-key.pem
  chmod 0640 /etc/nginx/certs/dashboards-key.pem
  ok "сертификаты распределены"
}

# internal_users.yml: пароли хешируются заранее, чтобы security-индекс
# инициализировался из наших файлов при первом старте
# (plugins.security.allow_default_init_security_index: true).
#
# В файл попадают ВСЕ пользователи стенда. Это важно: securityadmin -f
# заменяет список внутренних пользователей целиком, поэтому файл с одним
# admin при каждом применении стирал бы log_writer и остальных, созданных
# через REST API. Роли и их сопоставления задаёт скрипт 04 через API — сюда
# они не дублируются.
# Роль "admin" сопоставлена с all_access в roles_mapping.yml из дистрибутива.
htpasswd_hash() {
  htpasswd -bnBC 10 '' "$1" | tr -d ':\n'
}

write_internal_users() {
  log "Подготовка internal_users.yml (хеши паролей всех пользователей)"
  local users_block="" hash

  hash="$(htpasswd_hash "${OS_ADMIN_PASSWORD}")"
  users_block+="${OS_ADMIN_USER}:
  hash: \"${hash}\"
  reserved: true
  backend_roles:
    - \"admin\"
  description: \"Администратор лабораторной №2\"

"

  # make_entry <логин> <пароль> <описание>
  while IFS='|' read -r user pass desc; do
    [[ -n "${user}" ]] || continue
    hash="$(htpasswd_hash "${pass}")"
    users_block+="${user}:
  hash: \"${hash}\"
  reserved: false
  backend_roles: []
  attributes:
    description: \"${desc}\"
  description: \"${desc}\"

"
  done <<EOF
${OS_WRITER_USER}|${OS_WRITER_PASSWORD}|Перекладчик Fluent Bit
${OS_READER_USER}|${OS_READER_PASSWORD}|Чтение логов для отчётов
${OS_METRICS_USER}|${OS_METRICS_PASSWORD}|Сбор метрик Prometheus
${OS_DASH_USER}|${OS_DASH_PASSWORD}|Пользователь Dashboards
${OS_OPERATOR_USER}|${OS_OPERATOR_PASSWORD}|Оператор лабораторной
EOF

  local cn
  for cn in "${NODES[@]}"; do
    {
      cat <<'EOF'
# Создано скриптом lab2-opensearch/scripts/02_certs.sh
# Блок _meta обязателен: без него security-плагин не инициализирует
# security-индекс ("A version of 2 must have a _meta key for INTERNALUSERS").
_meta:
  type: "internalusers"
  config_version: 2

EOF
      printf '%s' "${users_block}"
    } > "${OS_CONF_ROOT}/${cn}/opensearch-security/internal_users.yml"
  done
  chown -R "${OS_USER}:${OS_USER}" "${OS_CONF_ROOT}"
  ok "internal_users.yml обновлён (admin + 5 пользователей стенда)"
}

# Применение конфигурации безопасности к уже работающему кластеру.
# Нужно при смене пароля администратора: security-индекс создаётся один раз
# при первом старте, и правка internal_users.yml на диске сама по себе не
# действует. securityadmin аутентифицируется по admin-сертификату, поэтому
# работает и после смены пароля.
apply_security_config() {
  local tool="${OS_HOME}/plugins/opensearch-security/tools/securityadmin.sh"
  [[ -f "${tool}" ]] || { warn "securityadmin не найден — пропускаю применение конфигурации"; return 0; }
  if ! curl -sS --cacert "${OS_CA}" -o /dev/null "https://127.0.0.1:${HTTP_PORTS[0]}" 2>/dev/null; then
    warn "кластер не отвечает — конфигурация безопасности применится при первом старте"
    return 0
  fi
  # Именно -f internal_users.yml, а не -cd каталога: полное применение
  # перезаписало бы роли и сопоставления файлами из дистрибутива.
  log "Применение конфигурации безопасности (securityadmin -f internal_users.yml)"
  if OPENSEARCH_JAVA_HOME="${OS_HOME}/jdk" bash "${tool}" \
      -f "${OS_CONF_ROOT}/${NODES[0]}/opensearch-security/internal_users.yml" \
      -icl -nhnv \
      -cacert "${OS_CONF_ROOT}/${NODES[0]}/root-ca.pem" \
      -cert "${CERT_DIR}/admin.pem" -key "${CERT_DIR}/admin-key.pem" 2>&1 |
      grep -E 'SUCC|ERR|FAIL|Done' | tail -4; then
    ok "конфигурация безопасности применена"
  else
    warn "securityadmin завершился с ошибкой (смотри выше)"
  fi
}

main() {
  gen_ca
  gen_admin_cert
  gen_node_certs
  distribute_to_nodes
  write_internal_users
  apply_security_config
  ok "TLS-материалы готовы"
}

main "$@"
