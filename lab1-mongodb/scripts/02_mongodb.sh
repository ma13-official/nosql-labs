#!/usr/bin/env bash
# 02_mongodb.sh — настройка базы, пользователь и загрузка данных

set -euo pipefail

export_env

section "Создание пользователя лаборатории"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("admin");
  db.createUser({
    user: "${MONGO_APP_USER}",
    pwd: "${MONGO_APP_PASSWORD}",
    roles: [
      { role: "readWrite", db: "${MONGO_DB_NAME}" },
      { role: "dbAdmin", db: "${MONGO_DB_NAME}" }
    ]
  });
'

section "Создание базы данных и коллекции"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  db.createCollection("${MONGO_COLLECTION}");
  db.${MONGO_COLLECTION}.createIndex({ order_id: 1 });
  db.${MONGO_COLLECTION}.createIndex({ user_id: 1, status: 1 });
  db.${MONGO_COLLECTION}.createIndex({ created_at: -1 });
'

section "Генерация тестовых данных"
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

# Выгружаем в JSON для последующего импорта
with open("/tmp/orders_gen.json", "w") as f:
    json.dump(orders, f, indent=2)

print(f"✅ Generated {doc_count} orders to /tmp/orders_gen.json")
PY

section "Импорт данных в MongoDB"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  var docs = JSON.parse(file("/tmp/orders_gen.json").read());
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  var result = db.${MONGO_COLLECTION}.insertMany(docs);
  print("Inserted " + result.insertedIds.length + " documents");
'

section "Создание индексов после загрузки"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Indexes:");
  db.${MONGO_COLLECTION}.getIndexes().forEach(function(i) { printjson(i); });
'

echo "✅ MongoDB lab 2 complete — data loaded with indexes"