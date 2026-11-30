// Генератор учебной нагрузки. Запускается 07_loadtest.sh в нескольких процессах.
// Параметры: LOAD_SECONDS, LOAD_WORKER.
// Создаёт документы с synthetic:true, чтобы их можно было безопасно удалить.

const seconds = Number(process.env.LOAD_SECONDS || 60);
const worker = Number(process.env.LOAD_WORKER || 1);
const shop = db.getSiblingDB("study_shop");
const logs = db.getSiblingDB("study_logs");
const endAt = Date.now() + seconds * 1000;
const stats = { worker, seconds, inserts: 0, finds: 0, updates: 0, aggregates: 0, log_inserts: 0 };
let i = 0;

while (Date.now() < endAt) {
  const key = `${worker}-${Date.now()}-${i}`;
  const sku = `SKU-${String((i % 120) + 1).padStart(4, "0")}`;

  shop.orders.insertOne({
    order_no: `LOAD-${key}`,
    sku,
    qty: (i % 5) + 1,
    total: NumberDecimal("99.90"),
    status: ["new", "paid", "shipped"][i % 3],
    synthetic: true,
    created_at: new Date(),
  });
  stats.inserts += 1;

  shop.orders.find({ sku, synthetic: true }).limit(10).toArray();
  stats.finds += 1;

  shop.orders.updateOne({ order_no: `LOAD-${key}` }, { $set: { status: "paid" } });
  stats.updates += 1;

  if (i % 10 === 0) {
    shop.orders
      .aggregate([
        { $match: { synthetic: true } },
        { $group: { _id: "$status", n: { $sum: 1 } } },
      ])
      .toArray();
    stats.aggregates += 1;
  }

  logs.events.insertOne({
    level: "INFO",
    service: `load-worker-${worker}`,
    message: `load iteration ${i}`,
    synthetic: true,
    ts: new Date(),
  });
  stats.log_inserts += 1;

  i += 1;
}

print(JSON.stringify(stats));
