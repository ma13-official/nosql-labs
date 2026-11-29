#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
cat > /etc/prometheus/prometheus.yml <<EOF
global:
  scrape_interval: 5s
scrape_configs:
  - job_name: neo4j
    static_configs:
      - targets: ["127.0.0.1:${EXPORTER_PORT}"]
EOF
/opt/prometheus/promtool check config /etc/prometheus/prometheus.yml
cat > /etc/systemd/system/prometheus.service <<'EOF'
[Unit]
Description=Prometheus lab5
After=network.target neo4j-exporter.service
[Service]
User=prometheus
ExecStart=/opt/prometheus/prometheus --config.file=/etc/prometheus/prometheus.yml --storage.tsdb.path=/var/lib/prometheus --web.listen-address=127.0.0.1:9090
Restart=on-failure
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now prometheus
systemctl restart prometheus
for i in {1..30}; do
  result="$(curl -sf --get 'http://127.0.0.1:9090/api/v1/query' --data-urlencode 'query=neo4j_up' 2>/dev/null || true)"
  if jq -e '.data.result | length > 0 and all(.[]; .value[1] == "1")' <<< "${result}" >/dev/null 2>&1; then
    ok "Prometheus: neo4j_up=1"; exit 0
  fi
  sleep 1
done
die "Prometheus не видит Neo4j"
