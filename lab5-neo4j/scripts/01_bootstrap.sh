#!/usr/bin/env bash
# Этап 1/6. Подготовка хоста: Java 21, Neo4j 2026.10.0 Community из официального
# тарбола, APOC core, systemd-юнит, Prometheus и Grafana. Всё нативно, без Docker.
#
# Версия скрипта: lab5-neo4j (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

case "$(uname -m)" in
  x86_64)  DEB_ARCH="amd64" ;;
  aarch64) DEB_ARCH="arm64" ;;
  *) die "Неподдерживаемая архитектура: $(uname -m)" ;;
esac

NEO4J_TARBALL="neo4j-community-${NEO4J_VERSION}-unix.tar.gz"
NEO4J_DIR="/opt/neo4j-community-${NEO4J_VERSION}"

download() {
  local url="$1" dest="$2"
  if [[ -s "${dest}" ]]; then
    ok "уже скачано: $(basename "${dest}")"
    return 0
  fi
  curl -fsSL --retry 3 --retry-delay 3 "${url}" -o "${dest}.part"
  mv "${dest}.part" "${dest}"
  ok "скачано: $(basename "${dest}") ($(du -h "${dest}" | cut -f1))"
}

install_packages() {
  log "Установка пакетов дистрибутива"
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    ca-certificates curl jq tar procps \
    openjdk-21-jre-headless python3 >/dev/null
  ok "java: $(java -version 2>&1 | head -1)"
  ok "python: $(python3 --version | awk '{print $2}')"
}

create_directories() {
  log "Пользователь и каталоги Neo4j"
  id -u "${NEO4J_USER}" >/dev/null 2>&1 || \
    useradd --system --home-dir "${NEO4J_DATA}" --shell /usr/sbin/nologin "${NEO4J_USER}"

  install -d -m 0755 "${NEO4J_ETC}" "${CACHE_DIR}" "${APP_DIR}" "${EXPORTER_DIR}"
  install -d -m 0755 "${BENCH_PROM_DIR}"
  install -d -m 0750 -o "${NEO4J_USER}" -g "${NEO4J_USER}" \
    "${NEO4J_DATA}" "${NEO4J_DATA}/data" "${NEO4J_DATA}/import" "${NEO4J_LOGS}"
  ok "каталоги: ${NEO4J_DATA} (данные), ${NEO4J_ETC} (конфиг), ${NEO4J_LOGS} (логи)"
}

install_neo4j() {
  log "Установка Neo4j ${NEO4J_VERSION} (Community, ${DEB_ARCH})"
  download "https://dist.neo4j.org/${NEO4J_TARBALL}" "${CACHE_DIR}/${NEO4J_TARBALL}"

  if [[ ! -x "${NEO4J_DIR}/bin/neo4j" ]]; then
    tar -xzf "${CACHE_DIR}/${NEO4J_TARBALL}" -C /opt
  fi
  ln -sfn "${NEO4J_DIR}" "${NEO4J_HOME}"

  # APOC core лежит в поставке (labs/), но не активирован: копируем в plugins.
  install -d -m 0755 "${NEO4J_PLUGINS}"
  install -m 0644 "${NEO4J_DIR}/labs/${APOC_FILE}" "${NEO4J_PLUGINS}/${APOC_FILE}"

  chown -R "${NEO4J_USER}:${NEO4J_USER}" "${NEO4J_DIR}" "${NEO4J_PLUGINS}"
  ok "Neo4j установлен: $(runuser -u "${NEO4J_USER}" -- "${NEO4J_HOME}/bin/neo4j" --version 2>&1 | head -1)"
  ok "APOC: ${APOC_FILE} в ${NEO4J_PLUGINS}"
}

render_config() {
  log "Конфигурация ${NEO4J_ETC}/neo4j.conf"
  export NEO4J_HTTP_PORT NEO4J_BOLT_PORT NEO4J_DATA NEO4J_LOGS NEO4J_HOME
  export NEO4J_HEAP="${NEO4J_HEAP:-1g}"
  export NEO4J_PAGECACHE="${NEO4J_PAGECACHE:-512m}"
  render_template "${LAB_DIR}/neo4j/neo4j.conf.template" "${NEO4J_ETC}/neo4j.conf"
  chown root:"${NEO4J_USER}" "${NEO4J_ETC}/neo4j.conf"
  chmod 0640 "${NEO4J_ETC}/neo4j.conf"

  if ! NEO4J_CONF="${NEO4J_ETC}" runuser -u "${NEO4J_USER}" -- \
      "${NEO4J_HOME}/bin/neo4j-admin" server validate-config >/tmp/lab5-validate.log 2>&1; then
    cat /tmp/lab5-validate.log >&2
    die "конфигурация Neo4j не прошла валидацию"
  fi
  ok "конфигурация валидна: localhost:${NEO4J_HTTP_PORT}, heap ${NEO4J_HEAP}, page cache ${NEO4J_PAGECACHE}"
}

set_initial_password() {
  log "Пароль администратора Neo4j"
  if [[ -d "${NEO4J_DATA}/data/databases/system" ]]; then
    ok "учётные данные уже заданы (повторная установка не меняет пароль)"
    return 0
  fi
  NEO4J_CONF="${NEO4J_ETC}" runuser -u "${NEO4J_USER}" -- \
    "${NEO4J_HOME}/bin/neo4j-admin" dbms set-initial-password "${NEO4J_ADMIN_PASSWORD}" >/dev/null
  ok "пароль пользователя ${NEO4J_ADMIN_USER} задан до первого старта"
}

install_unit() {
  log "systemd-юнит neo4j-lab5 (автозапуск)"
  cat > /etc/systemd/system/neo4j-lab5.service <<EOF
[Unit]
Description=Neo4j ${NEO4J_VERSION} (лабораторная 5)
After=network.target
Wants=network-online.target

[Service]
Type=simple
User=${NEO4J_USER}
Group=${NEO4J_USER}
Environment=NEO4J_HOME=${NEO4J_HOME}
Environment=NEO4J_CONF=${NEO4J_ETC}
ExecStart=${NEO4J_HOME}/bin/neo4j console
LimitNOFILE=65536
Restart=on-failure
RestartSec=5
TimeoutStopSec=120

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable neo4j-lab5 >/dev/null
  ok "neo4j-lab5.service включён в автозапуск"
}

start_neo4j() {
  log "Запуск Neo4j"
  systemctl reset-failed neo4j-lab5 >/dev/null 2>&1 || true
  systemctl restart neo4j-lab5
  wait_neo4j 240 || {
    journalctl -u neo4j-lab5 -n 40 --no-pager >&2
    die "Neo4j не поднялся за 240 с"
  }
  systemctl is-active --quiet neo4j-lab5 || die "HTTP отвечает, но управляемый сервис Neo4j не активен"
  ok "Neo4j отвечает: $(curl -s "http://127.0.0.1:${NEO4J_HTTP_PORT}/" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("neo4j_version","?"))' 2>/dev/null || echo 'ok')"
}

install_prometheus_grafana() {
  log "Установка Prometheus ${PROMETHEUS_VERSION} и Grafana ${GRAFANA_VERSION}"
  download "https://github.com/prometheus/prometheus/releases/download/v${PROMETHEUS_VERSION}/prometheus-${PROMETHEUS_VERSION}.linux-${DEB_ARCH}.tar.gz" \
    "${CACHE_DIR}/prometheus.tar.gz"
  download "https://dl.grafana.com/oss/release/grafana-${GRAFANA_VERSION}.linux-${DEB_ARCH}.tar.gz" \
    "${CACHE_DIR}/grafana.tar.gz"

  local tmp
  tmp="$(mktemp -d)"
  if [[ ! -x /opt/prometheus/prometheus ]]; then
    install -d /opt/prometheus /etc/prometheus /var/lib/prometheus
    tar -xzf "${CACHE_DIR}/prometheus.tar.gz" -C "${tmp}"
    cp -a "${tmp}"/prometheus-*.linux-*/'.' /opt/prometheus/
  fi
  if [[ ! -x "/opt/grafana-${GRAFANA_VERSION}/bin/grafana" ]]; then
    tar -xzf "${CACHE_DIR}/grafana.tar.gz" -C /opt
    ln -sfn "/opt/grafana-${GRAFANA_VERSION}" /opt/grafana
  fi
  rm -rf "${tmp}"

  id -u prometheus >/dev/null 2>&1 || \
    useradd --system --no-create-home --shell /usr/sbin/nologin prometheus
  id -u grafana >/dev/null 2>&1 || \
    useradd --system --home /var/lib/grafana --shell /usr/sbin/nologin grafana
  install -d -o prometheus -g prometheus /var/lib/prometheus /etc/prometheus
  install -d -o grafana -g grafana /var/lib/grafana /var/log/grafana
  # Тарболл распакован с uid сборки: без chown обновлятор плагинов падает
  # с permission denied и снимает регистрацию плагинов.
  chown -R grafana:grafana "/opt/grafana-${GRAFANA_VERSION}"
  ok "Prometheus и Grafana установлены"
}

main() {
  head1 "Лабораторная 5: Neo4j — антифрод интернет-магазина"
  ok "хост: $(. /etc/os-release && echo "${PRETTY_NAME}"), $(uname -m), $(nproc) vCPU"
  install_packages
  create_directories
  install_neo4j
  render_config
  set_initial_password
  install_unit
  start_neo4j
  install_prometheus_grafana
  ok "Этап 1 завершён: Neo4j ${NEO4J_VERSION}, Prometheus ${PROMETHEUS_VERSION}, Grafana ${GRAFANA_VERSION}"
}

main "$@"