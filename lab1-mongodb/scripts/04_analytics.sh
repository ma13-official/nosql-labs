#!/usr/bin/env bash
# 04_analytics.sh — аналитика на основе данных MongoDB

set -euo pipefail

export_env

section "Аналитика: воронка конверсии"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("=== Conversion funnel ===");
  print("Total: " + db.${MONGO_COLLECTION}.countDocuments({}));
  print("Delivered: " + db.${MONGO_COLLECTION}.countDocuments({status: "delivered"}));
  print("Cancelled: " + db.${MONGO_COLLECTION}.countDocuments({status: "cancelled"}));
  print("Returned: " + db.${MONGO_COLLECTION}.countDocuments({status: "returned"}));
  delivered = db.${MONGO_COLLECTION}.countDocuments({status: "delivered"});
  total = db.${MONGO_COLLECTION}.countDocuments({});
  if total > 0 {
    print("Delivery rate: " + ((delivered / total) * 100).toFixed(2) + "%");
  }
'

section "Аналитика: выручка по дням"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("=== Daily revenue ===");
  db.${MONGO_COLLECTION}.aggregate([
    { $match: { status: "delivered" } },
    { $group: {
        _id: { $dateTrunc: { date: "$created_at", unit: "day" } },
        revenue: { $sum: "$amount" },
        orders: { $sum: 1 }
      }
    },
    { $sort: { _id: 1 } }
  ]).forEach(function(r) {
    date = r._id.toDate();
    print(date.toISOString().split("T")[0] + ": $" + r.revenue.toFixed(2) + " (" + r.orders + " ord)");
  });
'

section "Аналитика: пользователи с большим чеком"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("=== Users with high spend ===");
  db.${MONGO_COLLECTION}.aggregate([
    { $group: {
        _id: "$user_id",
        total_spent: { $sum: "$amount" },
        order_count: { $sum: 1 }
      }
    },
    { $match: { total_spent: { $gt: 5000 } } },
    { $sort: { total_spent: -1 } },
    { $limit: 10 }
  ]).forEach(function(r) {
    print("User " + r._id + ": $" + r.total_spent.toFixed(2) + " in " + r.order_count + " orders");
  });
'

section "Аналитика: топ категорий"
mongosh -u "$MONGO_ROOT_USER" -p "$MONGO_ROOT_PASSWORD" --authenticationDatabase admin --eval '
  db = db.getSiblingDB("${MONGO_DB_NAME}");
  print("=== Revenue by category ===");
  db.${MONGO_COLLECTION}.aggregate([
    { $group: {
        _id: "$category",
        total_revenue: { $sum: "$amount" },
        order_count: { $sum: 1 }
      }
    },
    { $sort: { total_revenue: -1 } }
  ]).forEach(function(r) {
    print(r._id + ": $" + r.total_revenue.toFixed(2) + " (" + r.order_count + " заказов)");
  });
'

echo "✅ MongoDB analytics complete"