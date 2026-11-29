#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
install -d -m 0755 "${APP_DIR}" "${BENCH_PROM_DIR}" /etc/lab5
cp "${LAB_DIR}"/app/*.py "${APP_DIR}/"
# Community не имеет отдельной read-only RBAC-роли: локальный exporter использует
# admin, секрет доступен только root через systemd EnvironmentFile.
python3 - "${NEO4J_ADMIN_PASSWORD}" > /etc/lab5/exporter.env <<'PY'
import json,sys
print('NEO4J_ADMIN_PASSWORD='+json.dumps(sys.argv[1]))
print('BENCH_PROM_DIR=/var/lib/lab5-bench')
PY
chmod 0600 /etc/lab5/exporter.env
cat > /etc/systemd/system/neo4j-exporter.service <<EOF
[Unit]
Description=Neo4j lab5 Prometheus exporter
After=neo4j-lab5.service
[Service]
User=neo4j
EnvironmentFile=/etc/lab5/exporter.env
ExecStart=/usr/bin/python3 ${APP_DIR}/exporter.py
Restart=on-failure
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now neo4j-exporter
systemctl restart neo4j-exporter
for i in {1..30}; do
  if curl -sf "http://127.0.0.1:${EXPORTER_PORT}/metrics" > "${EVIDENCE_DIR}/exporter.txt" && grep -q '^neo4j_up 1' "${EVIDENCE_DIR}/exporter.txt"; then
    ok "Exporter отдаёт реальные метрики графа"; exit 0
  fi
  sleep 1
done
die "Exporter не подтвердил доступность Neo4j"
