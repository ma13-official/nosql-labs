#!/usr/bin/env bash
# Часть 1. Подготовка хоста: установка OpenSearch 3.8, Dashboards, nginx,
# Fluent Bit, Prometheus и Grafana. Всё нативно, без Docker.
#
# Версия скрипта: lab2-opensearch (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

case "$(uname -m)" in
  x86_64)  OS_ARCH="linux-x64";   DEB_ARCH="amd64" ;;
  aarch64) OS_ARCH="linux-arm64"; DEB_ARCH="arm64" ;;
  *) die "Неподдерживаемая архитектура: $(uname -m)" ;;
esac

PROMETHEUS_VERSION="${PROMETHEUS_VERSION:-3.15.0}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.2.4}"
PROM_EXPORTER_VERSION="${PROM_EXPORTER_VERSION:-3.8.0.0}"
CACHE_DIR="/var/cache/lab2"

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
    ca-certificates curl gnupg jq openssl apache2-utils procps tar xz-utils \
    nginx >/dev/null
  ok "nginx: $(nginx -v 2>&1 | head -1), openssl: $(openssl version | awk '{print $2}')"
}

download_opensearch() {
  log "Загрузка OpenSearch ${OS_VERSION} и Dashboards ${OS_DASHBOARDS_VERSION} (${OS_ARCH})"
  install -d -m 0755 "${CACHE_DIR}"
  download "https://artifacts.opensearch.org/releases/bundle/opensearch/${OS_VERSION}/opensearch-${OS_VERSION}-${OS_ARCH}.tar.gz" \
    "${CACHE_DIR}/opensearch-${OS_VERSION}-${OS_ARCH}.tar.gz"
  download "https://artifacts.opensearch.org/releases/bundle/opensearch-dashboards/${OS_DASHBOARDS_VERSION}/opensearch-dashboards-${OS_DASHBOARDS_VERSION}-${OS_ARCH}.tar.gz" \
    "${CACHE_DIR}/opensearch-dashboards-${OS_DASHBOARDS_VERSION}-${OS_ARCH}.tar.gz"

  if [[ ! -x "${OS_HOME}/bin/opensearch" ]]; then
    rm -rf "${OS_HOME}"
    tar -xzf "${CACHE_DIR}/opensearch-${OS_VERSION}-${OS_ARCH}.tar.gz" -C /opt
    mv "/opt/opensearch-${OS_VERSION}" "${OS_HOME}"
    ok "OpenSearch распакован в ${OS_HOME}"
  fi

  if [[ ! -x "${OS_DASHBOARDS_HOME}/bin/opensearch-dashboards" ]]; then
    rm -rf "${OS_DASHBOARDS_HOME}"
    tar -xzf "${CACHE_DIR}/opensearch-dashboards-${OS_DASHBOARDS_VERSION}-${OS_ARCH}.tar.gz" -C /opt
    mv "/opt/opensearch-dashboards-${OS_DASHBOARDS_VERSION}" "${OS_DASHBOARDS_HOME}"
    ok "Dashboards распакован в ${OS_DASHBOARDS_HOME}"
  fi
}

create_user_and_dirs() {
  log "Создание пользователя и каталогов"
  id -u "${OS_USER}" >/dev/null 2>&1 || \
    useradd --system --home-dir "${OS_HOME}" --shell /usr/sbin/nologin "${OS_USER}"

  install -d -m 0755 "${OS_CONF_ROOT}/certs" "${OS_LOG_ROOT}"
  for node in "${NODES[@]}"; do
    install -d -m 0755 "${OS_CONF_ROOT}/${node}"
    install -d -m 0750 -o "${OS_USER}" -g "${OS_USER}" "${OS_DATA_ROOT}/${node}" "${OS_LOG_ROOT}/${node}"
  done
  chown -R "${OS_USER}:${OS_USER}" "${OS_DATA_ROOT}" "${OS_LOG_ROOT}"
  ok "каталоги готовы"
}

install_prometheus_grafana() {
  log "Установка Prometheus ${PROMETHEUS_VERSION} и Grafana ${GRAFANA_VERSION}"
  local tmp
  tmp="$(mktemp -d)"

  download "https://github.com/prometheus/prometheus/releases/download/v${PROMETHEUS_VERSION}/prometheus-${PROMETHEUS_VERSION}.linux-${DEB_ARCH}.tar.gz" \
    "${CACHE_DIR}/prometheus.tar.gz"

  download "https://dl.grafana.com/oss/release/grafana-${GRAFANA_VERSION}.linux-${DEB_ARCH}.tar.gz" \
    "${CACHE_DIR}/grafana.tar.gz"

  if [[ ! -x /opt/prometheus/prometheus ]]; then
    install -d /opt/prometheus /etc/prometheus /var/lib/prometheus
    tar -xzf "${CACHE_DIR}/prometheus.tar.gz" -C "${tmp}"
    cp -a "${tmp}"/prometheus-*.linux-*"/." /opt/prometheus/
  fi

  if [[ ! -x "/opt/grafana-${GRAFANA_VERSION}/bin/grafana" ]]; then
    tar -xzf "${CACHE_DIR}/grafana.tar.gz" -C /opt
    ln -sfn "/opt/grafana-${GRAFANA_VERSION}" /opt/grafana
  fi

  id -u prometheus >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin prometheus
  id -u grafana >/dev/null 2>&1 || useradd --system --home /var/lib/grafana --shell /usr/sbin/nologin grafana
  install -d -o prometheus -g prometheus /var/lib/prometheus
  install -d -o grafana -g grafana /var/lib/grafana /var/log/grafana
  rm -rf "${tmp}"
  ok "Prometheus и Grafana установлены"
}

install_fluentbit() {
  log "Установка Fluent Bit"
  if command -v fluent-bit >/dev/null 2>&1; then
    ok "fluent-bit уже установлен: $(fluent-bit --version 2>&1 | head -1)"
    return 0
  fi
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://packages.fluentbit.io/fluentbit.key \
    | gpg --dearmor --yes -o /etc/apt/keyrings/fluent-bit.gpg
  echo "deb [signed-by=/etc/apt/keyrings/fluent-bit.gpg] https://packages.fluentbit.io/ubuntu/noble noble main" \
    > /etc/apt/sources.list.d/fluent-bit.list
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fluent-bit >/dev/null
  ok "$(dpkg-query -W -f='${Version}' fluent-bit)"
}

main() {
  install_packages
  download_opensearch
  create_user_and_dirs
  install_prometheus_grafana
  install_fluentbit
  ok "Подготовка хоста завершена"
}

main "$@"
