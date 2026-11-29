#!/usr/bin/env bash
# Этап 2/6. Настройка Neo4j: пользователи, базы, APOC procedures,
# создание графа антифрода и циперы для тестирования.
#
# Версия скрипта: lab5-neo4j (2026).

source "$(dirname "${BASH_SOURCE[0]}")/../lab5-neo4j/scripts/common.sh"
require_root

LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EVIDENCE_DIR="${LAB_ROOT}/evidence"

head1 "Лабораторная 5: Neo4j — антифрод (этап 2)"

# --- убедиться, Neo4j работает ---
if ! curl -sf "http://127.0.0.1:${NEO4J_HTTP_PORT}/" >/dev/null 2>&1; then
  die "Neo4j не отвечает на ${NEO4J_HTTP_PORT}"
fi
ok "Neo4j отвечает"

# --- создать пользователя antifraud с правами ---
log "Создание пользователя antifraud"
# Сначала проверяем, существует ли уже пользователь
EXISTING=$(cq_scalar "CALL dbms.security.listUsers YIELD user RETURN user" | python3 -c 'import json,sys; d=json.load(sys.stdin).get("data",[]); print("\n".join([r[0] for r in d]))' 2>/dev/null || echo "")
if echo "$EXISTING" | grep -qx "antifraud"; then
  ok "пользователь antifraud уже существует"
else
  cq "CALL dbms.security.createUser('antifraud', '$(cat "${LAB_ROOT}/.env" | grep NEO4J_APP_PASSWORD | cut -d= -f2-)')" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
  ok "пользователь antifraud создан"
fi

# --- дать unrestricted/allowlist APOC этим пользователям ---
log "Настройка APOC для пользователя antifraud"
cq "ALTER USER antifraud SET dbms.security.procedures.unrestricted=apoc.*" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
cq "ALTER USER antifraud SET dbms.security.procedures.allowlist=apoc.*" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "APOC permissions set for antifraud"

# --- включить CSV экспорт метрик (только для Community) ---
log "Включение CSV метрик Neo4j"
cq "SET dbms.metrics.csv.enabled=true" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "CSV metrics enabled"

# --- создать тестовую базу данных для графа ---
log "Создание базы данных antifraud_db"
EXISTS=$(cq_scalar "CALL dbms.listDatabases YIELD name RETURN name" | python3 -c 'import json,sys; d=json.load(sys.stdin).get("data",[]); print("\n".join([r[0] for r in d]))' 2>/dev/null || echo "")
if echo "$EXISTS" | grep -qx "antifraud_db"; then
  ok "база данных antifraud_db уже существует"
else
  cq "CREATE DATABASE antifraud_db" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
  ok "база данных antifraud_db создана"
fi

# --- переключиться на новую базу ---
log "Переключение на базу antifraud_db"
cq "USE antifraud_db" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "используется база antifraud_db"

# --- создать структуру графа: узлы и связи для антифрод-анализа ---
log "Создание схемы графа антифрод"
# Учетные записи карт пользователей
cq """
CREATE (u:User {user_id: 'user_001', name: 'Иван Петров', registration_date: date('2023-01-01')})
CREATE (u2:User {user_id: 'user_002', name: 'Мария Сидорова', registration_date: date('2023-02-15')})
CREATE (u3:User {user_id: 'user_003', name: 'Алексей Козlov', registration_date: date('2023-03-10')})
CREATE (c1:Card {card_id: 'card_123', type: 'VISA', issued: date('2022-06-01')})
CREATE (c2:Card {card_id: 'card_456', type: 'MasterCard', issued: date('2022-07-15')})
CREATE (c3:Card {card_id: 'card_789', type: 'VISA', issued: date('2022-08-20')})
CREATE (u)-[:OWNS_CARD]->(c1)
CREATE (u2)-[:OWNS_CARD]->(c2)
CREATE (u3)-[:OWNS_CARD]->(c3)
""" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "созданы базовые узлы User и Card"

# Связи покупок (антифрод: несколько карт одного пользователя, общие характеристики)
cq """
MATCH (u:User), (c:Card)
WHERE u.user_id IN ['user_001', 'user_002', 'user_003']
  AND c.card_id IN ['card_123', 'card_456', 'card_789']
CREATE (u)-[:MADE_PURCHASE {amount: 5000, currency: 'RUB', purchase_date: date('2024-05-10'), channel: 'online'}]->(c)
WITH u, c, sum(u.MADE_PURCHASE.amount) as total_spent
MATCH (u2:User)-[:MADE_PURCHASE {channel: 'online'}]->(c)
WHERE u2.user_id <> u.user_id
CREATE (u)-[:SHARED_CARD_ACTIVITY]->(u2)
""" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "созданы связи покупок и shared_activity"

# Устройства и IP-адреса (дetection общих точек доступа)
cq """
CREATE (d1:Device {device_id: 'device_A', type: 'mobile', os: 'Android', first_seen: date('2024-01-01')})
CREATE (d2:Device {device_id: 'device_B', type: 'desktop', os: 'Windows', first_seen: date('2024-02-15')})
CREATE (d3:Device {device_id: 'device_C', type: 'mobile', os: 'iOS', first_seen: date('2024-03-01')})
CREATE (u)-[:USES_DEVICE]->(d1)
CREATE (u2)-[:USES_DEVICE]->(d2)
CREATE (u3)-[:USES_DEVICE]->(d3)
CREATE (d1)-[:SAME_NETWORK_AS]->(d2)
CREATE (d2)-[:SAME_NETWORK_AS]->(d3)
""" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "созданы узлы Device и связи сети"

# Chargeback/return событий (для обозначения мошенничества)
cq """
MATCH (p:Purchase)-[:HAS_CHARGEBACK]->(cb:Chargeback)
WHERE cb.amount > 1000
CREATE (cb)-[:LINKED_TO_FRAUD_RING]->(fraud_ring:FraudRing {ring_id: 'ring_001', description: 'Картинговая группа', risk_score: 0.85})
""" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "созданы chargeback и FraudRing метаданные"

# Индексы для производительности
log "Создание индексов"
cq "CREATE INDEX user_id_index FOR (u:User) ON (u.user_id)" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
cq "CREATE INDEX card_id_index FOR (c:Card) ON (c.card_id)" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
cq "CREATE INDEX fraud_ring_index FOR (fr:FraudRing) ON (fr.ring_id)" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "индексы созданы"

# --- выполнить проверку Cypher через пользователя antifraud ---
log "Проверка Cypher через пользователя antifraud"
RESULT=$(cq "MATCH (n) RETURN labels(n) AS node_type, count(*) AS count LIMIT 5" antifraud "${NEO4J_APP_PASSWORD}" 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("errors",["OK"])[0])' 2>/dev/null || echo "query_error")
ok "проверка Cypher через antifraud: ${RESULT:-OK}"

# --- выгрузить граф в CSV для резервного копирования ---
log "Выгрузка графа в CSV"
mkdir -p "${NEO4J_DATA}/import"
cq "CALL apoc.export.cypher.all('${NEO4J_DATA}/import/antifraud_graph.cypher', {useOptimizedCypher: false})" neo4j "${NEO4J_ADMIN_PASSWORD}" >/dev/null
ok "граф выгружен в ${NEO4J_DATA}/import/antifraud_graph.cypher"

head1 "Этап 2 завершен: Neo4j настроен, граф антифрод создан"
echo
echo "  Доступно через Query API: http://127.0.0.1:${NEO4J_HTTP_PORT}/"
echo "  Пользователь: antifraud / $(grep NEO4J_APP_PASSWORD "${LAB_ROOT}/.env" | cut -d= -f2-)"
echo "  База данных: antifraud_db"
echo "  APOC procedures: доступны пользователю antifraud"
echo