#!/usr/bin/env bash
# 03_scripts.sh — примеры Cypher-like запросов к MongoDB

set -euo pipefail

export_env

section "1. Общее количество заказов"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Total orders: " + db.${MONGO_COLLECTION}.countDocuments({}));
'

section "2. Заказы по статусу"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Status distribution:");
  db.${MONGO_COLLECTION}.aggregate([
    { $group: { _id: "$status", count: { $sum: 1 } } }
  ]).forEach(function(r) { print(r._id + ": " + r.count); });
'

section "3. Топ-5 пользователей по сумме заказов"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Top 5 users by total amount:");
  db.${MONGO_COLLECTION}.aggregate([
    { $group: { _id: "$user_id", total: { $sum: "$amount" } } },
    { $sort: { total: -1 } },
    { $limit: 5 }
  ]).forEach(function(r) { print(r._id + ": " + r.total.toString()); });
'

section "4. Средний чек по категориям"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Average amount by category:");
  db.${MONGO_COLLECTION}.aggregate([
    { $group: { _id: "$category", avg_amount: { $avg: "$amount" } } },
    { $sort: { avg_amount: -1 } }
  ]).forEach(function(r) { print(r._id + ": " + r.avg_amount.toFixed(2)); });
'

section "5. Заказы за последние 24 часа"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Orders in last 24h:");
  db.${MONGO_COLLECTION}.countDocuments({
    created_at: {
      $gte: new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString()
    }
  });
'

section "6. Пример проецирования поля"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("Sample projected document:");
  db.${MONGO_COLLECTION}.findOne({
    order_id: "ORD-000001"
  }, { order_id: 1, amount: 1, status: 1, _id: 0 }).forEach(function(d) { printjson(d); });
'

echo "✅ MongoDB scripts complete"