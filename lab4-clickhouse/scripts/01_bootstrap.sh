#!/usr/bin/env bash
# Часть 1. Подготовка хоста: ClickHouse LTS и Grafana.
# Всё нативно, без Docker: официальный tgz ClickHouse + systemd, Grafana из
# официального тарболла.
#
# Версия скрипта: lab4-clickhouse (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

case "$(uname -m)" in
  x86_64)  CH_ARCH="amd64"; DEB_ARCH="amd64" ;;
  aarch64) CH_ARCH="arm64"; DEB_ARCH="arm64" ;;
  *) die "Неподдерживаемая архитектура: $(uname -m)" ;;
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
    ca-certificates curl jq tar xz-utils procps python3 >/dev/null
  ok "python: $(python3 --version), curl: $(curl --version | head -1 | awk '{print $2}')"
}

install_clickhouse() {
  log "Установка ClickHouse ${CLICKHOUSE_VERSION} (LTS, ${CH_ARCH})"
  if [[ -x "${CLICKHOUSE_BIN}" ]] &&
     "${CLICKHOUSE_BIN}" client --version 2>/dev/null | grep -q "${CLICKHOUSE_VERSION}"; then
    ok "ClickHouse уже установлен: $(${CLICKHOUSE_BIN} client --version 2>/dev/null | head -1)"
    return 0
  fi

  install -d -m 0755 "${CACHE_DIR}"
  local tarball="clickhouse-common-static-${CLICKHOUSE_VERSION}-${CH_ARCH}.tgz"
  download "https://packages.clickhouse.com/tgz/lts/${tarball}" "${CACHE_DIR}/${tarball}"

  local tmp
  tmp="$(mktemp -d)"
  tar -xzf "${CACHE_DIR}/${tarball}" -C "${tmp}"

  # Официальный установщик из самого пакета: создаёт пользователя clickhouse,
  # каталоги, /etc/clickhouse-server и systemd-юнит clickhouse-server.
  local binary
  binary="$(find "${tmp}" -type f -path '*/usr/bin/clickhouse' | head -1)"
  [[ -n "${binary}" ]] || die "в архиве не найден бинарник clickhouse"
  chmod +x "${binary}"
  # setcap на arm64 в контейнере не нужен: сервер слушает только localhost.
  "${binary}" install --noninteractive >/dev/null
  rm -rf "${tmp}"

  ok "ClickHouse установлен: $(${CLICKHOUSE_BIN} client --version | head -1)"
}

write_systemd_unit() {
  log "systemd-юнит clickhouse-server (автозапуск)"
  # Официальный tgz-установщик создаёт бинарник, конфиги и пользователя, но
  # systemd-юнит в него не входит — пишем его сами (как для остальных лаб).
  id -u clickhouse >/dev/null 2>&1 ||
    useradd --system --home-dir "${CLICKHOUSE_LIB}" --shell /usr/sbin/nologin clickhouse
  cat > /etc/systemd/system/clickhouse-server.service <<'EOF'
[Unit]
Description=ClickHouse Server (лаба 4)
After=network.target

[Service]
Type=simple
User=clickhouse
Group=clickhouse
ExecStart=/usr/bin/clickhouse-server --config-file=/etc/clickhouse-server/config.xml
Restart=always
RestartSec=5
LimitNOFILE=262144

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable clickhouse-server >/dev/null
  ok "clickhouse-server.service включён в автозапуск"
}

install_grafana() {
  log "Установка Grafana ${GRAFANA_VERSION}"
  local tmp
  tmp="$(mktemp -d)"

  if [[ ! -x "/opt/grafana-${GRAFANA_VERSION}/bin/grafana" ]]; then
    download "https://dl.grafana.com/oss/release/grafana-${GRAFANA_VERSION}.linux-${DEB_ARCH}.tar.gz" \
      "${CACHE_DIR}/grafana.tar.gz"
    tar -xzf "${CACHE_DIR}/grafana.tar.gz" -C /opt
    ln -sfn "/opt/grafana-${GRAFANA_VERSION}" /opt/grafana
  fi

  id -u grafana >/dev/null 2>&1 ||
    useradd --system --home /var/lib/grafana --shell /usr/sbin/nologin grafana
  install -d -o grafana -g grafana /var/lib/grafana /var/log/grafana
  rm -rf "${tmp}"
  ok "Grafana установлена: $(/opt/grafana/bin/grafana --version 2>/dev/null | head -1)"
}

create_directories() {
  log "Создание каталогов"
  install -d -m 0755 "${CACHE_DIR}" "${EVIDENCE_DIR}"
  # ClickHouse установщик создаёт /etc/clickhouse-server/{config.d,users.d}
  # сам; проверяем, потому что от них зависит 02_clickhouse.sh.
  install -d -m 0755 "${CLICKHOUSE_ETC}/config.d" "${CLICKHOUSE_ETC}/users.d" \
    "${CLICKHOUSE_LIB}" "${CLICKHOUSE_LOG}"
  # Файлы тарболла Grafana принадлежат uid из сборки (не grafana). Без этого
  # фоновый обновлятор плагинов падает с permission denied и снимает плагины
  # источников данных с регистрации — панели показывают «нет данных».
  chown -R grafana:grafana "/opt/grafana-${GRAFANA_VERSION}" /var/lib/grafana /var/log/grafana
  chown -R clickhouse:clickhouse "${CLICKHOUSE_LIB}" "${CLICKHOUSE_LOG}"
  ok "каталоги готовы"
}

main() {
  install_packages
  install_clickhouse
  write_systemd_unit
  install_grafana
  create_directories
  ok "Подготовка хоста завершена: ClickHouse ${CLICKHOUSE_VERSION}, Grafana ${GRAFANA_VERSION}"
}

main "$@"
