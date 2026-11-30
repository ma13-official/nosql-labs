#!/usr/bin/env bash
# Часть 4. Мониторинг: Percona mongodb_exporter + Prometheus + Grafana.
# Всё ставится нативно (без Docker) на тот же хост, systemd-юниты включаются
# в автозапуск. Grafana: http://<host>:3000, Prometheus: http://<host>:9090.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

EXPORTER_VERSION="${EXPORTER_VERSION:-0.53.0}"
PROMETHEUS_VERSION="${PROMETHEUS_VERSION:-3.15.0}"
GRAFANA_VERSION="${GRAFANA_VERSION:-13.2.4}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-LabGrafana2026}"

case "$(uname -m)" in
  x86_64)  DEB_ARCH="amd64" ;;
  aarch64) DEB_ARCH="arm64" ;;
  *) die "Неподдерживаемая архитектура: $(uname -m)" ;;
esac

download_tarball() {
  local url="$1" dest="$2"
  curl -fsSL --retry 3 --retry-delay 2 "${url}" -o "${dest}"
}

install_exporter() {
  log "Установка Percona mongodb_exporter ${EXPORTER_VERSION}"
  local tmp tarball url
  tmp="$(mktemp -d)"
  tarball="${tmp}/exporter.tar.gz"
  url="https://github.com/percona/mongodb_exporter/releases/download/v${EXPORTER_VERSION}/mongodb_exporter-${EXPORTER_VERSION}.linux-${DEB_ARCH}.tar.gz"
  download_tarball "${url}" "${tarball}"
  tar -xzf "${tarball}" -C "${tmp}"
  install -m 0755 "${tmp}/mongodb_exporter-${EXPORTER_VERSION}.linux-${DEB_ARCH}/mongodb_exporter" /usr/local/bin/mongodb_exporter
  rm -rf "${tmp}"

  install -m 0600 /dev/null /etc/default/mongodb-exporter
  cat > /etc/default/mongodb-exporter <<EOF
MONGODB_URI=mongodb://${MONGO_EXPORTER_USER}:${MONGO_EXPORTER_PASSWORD}@${MONGO_HOST}:${MONGO_PORT}/?authSource=admin
EOF

  cat > /etc/systemd/system/mongodb-exporter.service <<'EOF'
[Unit]
Description=Percona MongoDB exporter
After=network.target mongod.service

[Service]
Type=simple
EnvironmentFile=/etc/default/mongodb-exporter
ExecStart=/usr/local/bin/mongodb_exporter --collect-all --web.listen-address=:9216 --mongodb.uri=${MONGODB_URI}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

install_prometheus() {
  log "Установка Prometheus ${PROMETHEUS_VERSION}"
  local tmp tarball url
  tmp="$(mktemp -d)"
  tarball="${tmp}/prometheus.tar.gz"
  url="https://github.com/prometheus/prometheus/releases/download/v${PROMETHEUS_VERSION}/prometheus-${PROMETHEUS_VERSION}.linux-${DEB_ARCH}.tar.gz"
  download_tarball "${url}" "${tarball}"
  tar -xzf "${tarball}" -C "${tmp}"
  install -d /opt/prometheus /etc/prometheus /var/lib/prometheus
  cp -a "${tmp}/prometheus-${PROMETHEUS_VERSION}.linux-${DEB_ARCH}/." /opt/prometheus/
  rm -rf "${tmp}"

  cat > /etc/prometheus/prometheus.yml <<'EOF'
global:
  scrape_interval: 5s
  evaluation_interval: 15s

scrape_configs:
  - job_name: mongodb
    static_configs:
      - targets: ["127.0.0.1:9216"]
EOF

  id -u prometheus >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin prometheus
  chown -R prometheus:prometheus /var/lib/prometheus /etc/prometheus

  cat > /etc/systemd/system/prometheus.service <<'EOF'
[Unit]
Description=Prometheus
After=network.target

[Service]
Type=simple
User=prometheus
Group=prometheus
ExecStart=/opt/prometheus/prometheus \
  --config.file=/etc/prometheus/prometheus.yml \
  --storage.tsdb.path=/var/lib/prometheus \
  --storage.tsdb.retention.time=15d \
  --web.listen-address=0.0.0.0:9090
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

install_grafana() {
  log "Установка Grafana ${GRAFANA_VERSION}"
  local tmp tarball url
  tmp="$(mktemp -d)"
  tarball="${tmp}/grafana.tar.gz"
  url="https://dl.grafana.com/oss/release/grafana-${GRAFANA_VERSION}.linux-${DEB_ARCH}.tar.gz"
  download_tarball "${url}" "${tarball}"
  tar -xzf "${tarball}" -C /opt
  rm -rf "${tmp}"
  ln -sfn "/opt/grafana-${GRAFANA_VERSION}" /opt/grafana

  id -u grafana >/dev/null 2>&1 || useradd --system --home /var/lib/grafana --shell /usr/sbin/nologin grafana
  install -d -o grafana -g grafana /var/lib/grafana /var/log/grafana
  install -d /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards /var/lib/grafana/dashboards

  cat > /etc/grafana/grafana.ini <<EOF
[paths]
data = /var/lib/grafana
logs = /var/log/grafana
plugins = /var/lib/grafana/plugins
provisioning = /etc/grafana/provisioning

[server]
http_addr = 0.0.0.0
http_port = 3000

[security]
admin_user = admin
admin_password = ${GRAFANA_ADMIN_PASSWORD}

[auth.anonymous]
enabled = true
org_name = Main Org.
org_role = Viewer

[analytics]
reporting_enabled = false
check_for_updates = false
EOF
  chown -R root:grafana /etc/grafana
  chmod 0640 /etc/grafana/grafana.ini

  cat > /etc/grafana/provisioning/datasources/prometheus.yml <<'EOF'
apiVersion: 1

datasources:
  - name: Prometheus
    type: prometheus
    access: proxy
    url: http://127.0.0.1:9090
    isDefault: true
    editable: false
EOF

  cat > /etc/grafana/provisioning/dashboards/mongodb.yml <<'EOF'
apiVersion: 1

providers:
  - name: mongodb-lab1
    folder: NoSQL Lab 1
    type: file
    disableDeletion: false
    updateIntervalSeconds: 10
    options:
      path: /var/lib/grafana/dashboards
EOF

  install -m 0644 "${LAB_DIR}/monitoring/grafana/dashboards/mongodb-lab1.json" \
    /var/lib/grafana/dashboards/mongodb-lab1.json
  chown -R grafana:grafana /var/lib/grafana

  cat > /etc/systemd/system/grafana.service <<'EOF'
[Unit]
Description=Grafana
After=network.target prometheus.service

[Service]
Type=simple
User=grafana
Group=grafana
WorkingDirectory=/opt/grafana
ExecStart=/opt/grafana/bin/grafana server --homepath /opt/grafana --config /etc/grafana/grafana.ini
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
}

ensure_exporter_user() {
  log "Создание пользователя ${MONGO_EXPORTER_USER} с ролью metrics_reader"
  EXPORTER_USER="${MONGO_EXPORTER_USER}" EXPORTER_PASSWORD="${MONGO_EXPORTER_PASSWORD}" \
  mongo_admin --eval '
    const admin = db.getSiblingDB("admin");
    const user = process.env.EXPORTER_USER;
    const pwd = process.env.EXPORTER_PASSWORD;
    if (!admin.getRole("metrics_reader")) {
      admin.createRole({ role: "metrics_reader", privileges: [], roles: [{ role: "clusterMonitor", db: "admin" }] });
    }
    if (admin.getUser(user)) {
      admin.changeUserPassword(user, pwd);
      admin.grantRolesToUser(user, [{ role: "metrics_reader", db: "admin" }]);
      print(`updated exporter user: ${user}`);
    } else {
      admin.createUser({ user: user, pwd: pwd, roles: [{ role: "metrics_reader", db: "admin" }] });
      print(`created exporter user: ${user}`);
    }
  '
}

enable_services() {
  systemctl daemon-reload
  systemctl enable mongodb-exporter prometheus grafana >/dev/null
  systemctl restart mongodb-exporter
  systemctl restart prometheus
  systemctl restart grafana
}

wait_http() {
  local url="$1" attempts="${2:-60}"
  for _ in $(seq 1 "${attempts}"); do
    curl -fsS "${url}" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

main() {
  ensure_exporter_user
  # Останавливаем сервисы, чтобы обновление бинарников не упиралось в ETXTBSY.
  systemctl stop mongodb-exporter prometheus grafana 2>/dev/null || true
  install_exporter
  install_prometheus
  install_grafana
  enable_services

  wait_http "http://127.0.0.1:9216/metrics" 60 || die "mongodb_exporter не отвечает"
  wait_http "http://127.0.0.1:9090/-/ready" 60 || die "Prometheus не отвечает"
  wait_http "http://127.0.0.1:3000/api/health" 90 || die "Grafana не отвечает"

  ok "Экспортёр метрик: http://$(hostname -I | awk '{print $1}'):9216/metrics"
  ok "Prometheus:       http://$(hostname -I | awk '{print $1}'):9090"
  ok "Grafana:          http://$(hostname -I | awk '{print $1}'):3000 (admin / ${GRAFANA_ADMIN_PASSWORD})"
}

main "$@"
