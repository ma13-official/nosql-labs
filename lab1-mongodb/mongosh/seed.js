// Учебные базы для лабораторной работы №1.
// Запускается без авторизации из 01_bootstrap.sh.
// Идемпотентен: повторный запуск не дублирует данные.

const shop = db.getSiblingDB("study_shop");
const logs = db.getSiblingDB("study_logs");

shop.products.drop();
shop.orders.drop();
shop.tickets.drop();
logs.events.drop();

const categories = ["books", "electronics", "garden", "sport", "toys"];

shop.products.insertMany(
  Array.from({ length: 120 }, (_, i) => ({
    sku: `SKU-${String(i + 1).padStart(4, "0")}`,
    title: `Product ${i + 1}`,
    category: categories[i % categories.length],
    price: NumberDecimal(((i % 90) + 10) + ".99"),
    stock: (i * 7) % 50,
    created_at: new Date(Date.now() - i * 3600_000),
  }))
);

shop.products.createIndex({ sku: 1 }, { unique: true });
shop.products.createIndex({ category: 1, price: -1 });

shop.orders.insertMany(
  Array.from({ length: 500 }, (_, i) => ({
    order_no: `ORD-${String(i + 1).padStart(5, "0")}`,
    sku: `SKU-${String((i % 120) + 1).padStart(4, "0")}`,
    qty: (i % 5) + 1,
    total: NumberDecimal((((i % 90) + 10) * ((i % 5) + 1)) + ".00"),
    status: ["new", "paid", "shipped", "cancelled"][i % 4],
    created_at: new Date(Date.now() - i * 1800_000),
  }))
);

shop.orders.createIndex({ order_no: 1 }, { unique: true });
shop.orders.createIndex({ status: 1, created_at: -1 });

shop.tickets.insertMany(
  Array.from({ length: 40 }, (_, i) => ({
    ticket_no: `TCK-${String(i + 1).padStart(3, "0")}`,
    subject: `Question #${i + 1}`,
    status: i % 3 === 0 ? "open" : "closed",
    priority: ["low", "normal", "high"][i % 3],
    updated_at: new Date(Date.now() - i * 7200_000),
  }))
);

logs.events.insertMany(
  Array.from({ length: 300 }, (_, i) => ({
    level: ["INFO", "WARN", "ERROR"][i % 3],
    service: ["api", "worker", "scheduler"][i % 3],
    message: `synthetic event ${i + 1}`,
    ts: new Date(Date.now() - i * 60_000),
  }))
);
logs.events.createIndex({ ts: -1 });
logs.events.createIndex({ level: 1, service: 1 });

printjson({
  study_shop: {
    products: shop.products.countDocuments(),
    orders: shop.orders.countDocuments(),
    tickets: shop.tickets.countDocuments(),
  },
  study_logs: { events: logs.events.countDocuments() },
});
