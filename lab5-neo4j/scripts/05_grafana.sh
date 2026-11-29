#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
install -d -m 0755 /etc/grafana/provisioning/{datasources,dashboards} /var/lib/grafana/dashboards
cat > /etc/grafana/grafana.ini <<EOF
[server]
http_addr = 127.0.0.1
http_port = ${GRAFANA_PORT}
[paths]
data = /var/lib/grafana
logs = /var/log/grafana
plugins = /var/lib/grafana/plugins
provisioning = /etc/grafana/provisioning
[security]
admin_user = admin
admin_password = ${GRAFANA_ADMIN_PASSWORD}
[analytics]
reporting_enabled = false
check_for_updates = false
EOF
cat > /etc/grafana/provisioning/datasources/prometheus.yml <<'EOF'
apiVersion: 1
datasources:
  - name: Prometheus
    uid: prometheus
    type: prometheus
    access: proxy
    url: http://127.0.0.1:9090
    isDefault: true
EOF
cat > /etc/grafana/provisioning/dashboards/lab5.yml <<'EOF'
apiVersion: 1
providers:
  - name: lab5
    type: file
    options:
      path: /var/lib/grafana/dashboards
EOF
cp "${LAB_DIR}/dashboards/neo4j-lab5.json" /var/lib/grafana/dashboards/
chown -R grafana:grafana /var/lib/grafana /var/log/grafana
cat > /etc/systemd/system/grafana.service <<'EOF'
[Unit]
Description=Grafana lab5
After=network.target prometheus.service
[Service]
User=grafana
WorkingDirectory=/opt/grafana
ExecStart=/opt/grafana/bin/grafana server --homepath=/opt/grafana --config=/etc/grafana/grafana.ini
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now grafana
systemctl restart grafana
for i in {1..60}; do
  curl -sf 'http://127.0.0.1:3000/api/health' >/dev/null && break
  sleep 1
done
# Проверка каждой панели через тот же источник, которым пользуется Grafana.
for i in {1..30}; do
  if curl -sf -u "admin:${GRAFANA_ADMIN_PASSWORD}" 'http://127.0.0.1:3000/api/dashboards/uid/neo4j-lab5' > "${EVIDENCE_DIR}/grafana-dashboard.json" 2>/dev/null; then break; fi
  sleep 1
done
jq -e '.dashboard.panels | length == 12' "${EVIDENCE_DIR}/grafana-dashboard.json" >/dev/null
while IFS= read -r expr; do
  ready=0
  for i in {1..30}; do
    body="$(curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" --get \
      'http://127.0.0.1:3000/api/datasources/proxy/uid/prometheus/api/v1/query' --data-urlencode "query=${expr}" 2>/dev/null || true)"
    if jq -e '.status == "success" and (.data.result | length > 0)' <<< "${body}" >/dev/null 2>&1; then
      ready=1; break
    fi
    sleep 1
  done
  [[ "${ready}" == 1 ]] || die "Нет данных панели ${expr}: ${body}"
  ok "Панель ${expr}: данные доступны через Grafana"
done < <(jq -r '.panels[].targets[].expr' "${LAB_DIR}/dashboards/neo4j-lab5.json")
ok "Grafana: 12 панелей проверены"
