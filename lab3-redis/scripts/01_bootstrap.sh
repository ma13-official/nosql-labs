#!/usr/bin/env bash
# Часть 1. Подготовка хоста: Redis (пакет Ubuntu), PostgreSQL, wrk,
# redis_exporter, Prometheus и Grafana. Всё нативно, без Docker.
#
# Версия скрипта: lab3-redis (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

case "$(uname -m)" in
  x86_64)  EX_ARCH="linux-amd64"; DEB_ARCH="amd64" ;;
  aarch64) EX_ARCH="linux-arm64"; DEB_ARCH="arm64" ;;
  *) die "Неподдерживаемая архитектектура: $(uname -m)" ;;
esac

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
    ca-certificates curl jq gnupg openssl procps tar xz-utils \
    python3 python3-venv python3-pip \
    postgresql postgresql-client \
    redis-server wrk >/dev/null

  # Стенд разворачивает собственные экземпляры Redis (02_redis.sh):
  # экземпляр и sentinel-сервис дистрибутива не используются.
  systemctl disable --now redis-server >/dev/null 2>&1 || true
  systemctl disable --now redis-sentinel >/dev/null 2>&1 || true

  ok "redis: $(redis-server --version | awk '{print $3}'), postgres: $(psql --version | awk '{print $3}'), $(wrk --version 2>&1 | head -1)"
}

create_directories() {
  log "Создание каталогов и пользователей"
  id -u "${REDIS_USER}" >/dev/null 2>&1 || \
    useradd --system --home-dir /var/lib/redis --shell /usr/sbin/nologin "${REDIS_USER}"
  id -u "${APP_USER}" >/dev/null 2>&1 || \
    useradd --system --home-dir /opt/lab3-redis --shell /usr/sbin/nologin "${APP_USER}"

  install -d -m 0755 "${CACHE_DIR}" "${EXPORTER_DIR}" /opt/lab3-redis /etc/lab3-redis
  install -d -m 0755 "${REDIS_ETC}"
  install -d -m 0750 -o "${REDIS_USER}" -g "${REDIS_USER}" "${REDIS_VAR}"
  local d
  for d in primary replica sentinel-1 sentinel-2 sentinel-3; do
    install -d -m 0750 -o "${REDIS_USER}" -g "${REDIS_USER}" "${REDIS_VAR}/${d}"
  done
  ok "каталоги готовы"
}

install_redis_exporter() {
  log "Установка redis_exporter"
  if [[ -x "${EXPORTER_BIN}" ]]; then
    ok "redis_exporter уже установлен: $("${EXPORTER_BIN}" --version 2>&1 | head -1)"
    return 0
  fi

  local tag="${REDIS_EXPORTER_VERSION}" tarball url
  if [[ -z "${tag}" ]]; then
    tag="$(curl -fsSL https://api.github.com/repos/oliver006/redis_exporter/releases/latest |
      jq -r '.tag_name // empty' 2>/dev/null || true)"
    [[ -n "${tag}" ]] || die "не удалось определить версию redis_exporter (GitHub API). Задайте REDIS_EXPORTER_VERSION в .env."
  fi
  [[ "${tag}" == v* ]] || tag="v${tag}"

  tarball="redis_exporter-${tag}.${EX_ARCH}.tar.gz"
  url="https://github.com/oliver006/redis_exporter/releases/download/${tag}/${tarball}"
  download "${url}" "${CACHE_DIR}/${tarball}"

  local tmp
  tmp="$(mktemp -d)"
  tar -xzf "${CACHE_DIR}/${tarball}" -C "${tmp}"
  install -m 0755 "$(find "${tmp}" -type f -name redis_exporter | head -1)" "${EXPORTER_BIN}"
  rm -rf "${tmp}"
  ok "redis_exporter установлен: $("${EXPORTER_BIN}" --version 2>&1 | head -1)"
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

main() {
  install_packages
  create_directories
  install_redis_exporter
  install_prometheus_grafana
  ok "Подготовка хоста завершена"
}

main "$@"
