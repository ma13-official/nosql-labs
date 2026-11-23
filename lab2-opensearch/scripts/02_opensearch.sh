#!/usr/bin/env bash
# 02_opensearch.sh — создание индекса и загрузка данных

set -euo pipefail

export_env

section "Создание индекса shop-orders"
curl -s -X PUT "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "mappings": {
      "properties": {
        "order_id": { "type": "keyword" },
        "user_id": { "type": "keyword" },
        "status": { "type": "keyword" },
        "amount": { "type": "float" },
        "created_at": { "type": "date" },
        "category": { "type": "keyword" }
      }
    },
    "settings": {
      "number_of_shards": 1,
      "number_of_replicas": 0
    }
  }' | jq .

section "Загрузка тестовых данных"
python3 - <<'PY'
import json, random, datetime

doc_count = int("${INITIAL_DOCUMENTS:-10000}")

orders = []
base_date = datetime.datetime(2026, 1, 1)

for i in range(doc_count):
    order = {
        "order_id": f"ORD-{i+1:06d}",
        "user_id": f"USER-{random.randint(1, 500):03d}",
        "status": random.choices(
            ["pending", "shipped", "delivered", "cancelled", "returned"],
            weights=[0.5, 0.25, 0.15, 0.05, 0.05]
        )[0],
        "amount": round(random.uniform(50, 5000), 2),
        "created_at": (base_date + datetime.timedelta(hours=random.randint(0, 720))).isoformat(),
        "category": random.choice(["electronics", "clothing", "books", "home", "sports"])
    }
    orders.append(order)

# Сохраняем в файл для bulk загрузки
with open("/tmp/orders_opensearch.json", "w") as f:
    for order in orders:
        # Bulk format
        action = {"index": {"_index": "${OPENSEARCH_INDEX}", _id: order["order_id"]}}
        f.write(json.dumps(action) + "\n")
        f.write(json.dumps(order) + "\n")

print(f"✅ Generated {doc_count} orders to /tmp/orders_opensearch.json (bulk format)")
PY

section "Bulk импорт в OpenSearch"
curl -s -X POST "http://localhost:${OPENSEARCH_PORT_HTTP}/_bulk" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  --data-binary @/tmp/orders_opensearch.json | jq '.'

section "Создание индексов после загрузки"
curl -s -X POST "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_refresh" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" | jq .

section "Проверка документации"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_count" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" | jq .

echo "✅ OpenSearch lab 2 complete — index with 10 000 documents"