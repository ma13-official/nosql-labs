#!/usr/bin/env bash
# Только чтение: запускать после остановки/запуска VM.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
wait_neo4j 120 || die "Neo4j не поднялся после запуска VM"
for unit in neo4j-lab5 neo4j-exporter prometheus grafana; do
  systemctl is-enabled --quiet "${unit}" || die "Автозапуск выключен: ${unit}"
  for i in {1..60}; do systemctl is-active --quiet "${unit}" && break; sleep 1; done
  systemctl is-active --quiet "${unit}" || die "Не запущен ${unit}"
  ok "${unit}: active/enabled"
done
[[ "$(cq_scalar 'MATCH (a:Account) RETURN count(a)')" == "${GEN_ACCOUNTS}" ]] || die "Данные после старта не совпали"
curl -fsS 'http://127.0.0.1:9104/metrics' | grep -q '^neo4j_up 1' || die "Exporter не видит БД"
ready=0
for i in {1..30}; do
  result="$(curl -sf --get 'http://127.0.0.1:9090/api/v1/query' --data-urlencode 'query=neo4j_up' || true)"
  if jq -e '.data.result | length > 0 and all(.[]; .value[1] == "1")' <<< "${result}" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[[ "${ready}" == 1 ]] || die "Prometheus не видит БД"
curl -fsS 'http://127.0.0.1:3000/api/health' | jq -e '.database == "ok"' >/dev/null
curl -fsS -u "admin:${GRAFANA_ADMIN_PASSWORD}" 'http://127.0.0.1:3000/api/dashboards/uid/neo4j-lab5' | jq -e '.dashboard.panels | length == 12' >/dev/null
ok "После холодного старта: ${GEN_ACCOUNTS} счетов, neo4j_up=1, Grafana 12 панелей"
