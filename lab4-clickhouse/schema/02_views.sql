-- Предрасчитанные агрегаты лабораторной №4.
--
-- Дашборд читает эти таблицы вместо raw-таблицы событий: 1.2 млн строк
-- событий превращаются в ~42 строки (7 дней × 6 категорий) и в ~35 строк
-- воронки. Движки выбраны по типу агрегации:
--   * sales_daily  — SummingMergeTree: достаточно складывать числа;
--   * funnel_daily — AggregatingMergeTree: уникальные сессии нельзя сложить,
--     нужно состояние uniq() (HLL) и uniqMerge() при чтении.

CREATE TABLE IF NOT EXISTS shop.sales_daily
(
    event_date Date,
    category   LowCardinality(String),
    orders     UInt64,
    units      UInt64,
    revenue    Decimal(18, 2),
    refunds    Decimal(18, 2)
)
ENGINE = SummingMergeTree
PARTITION BY toYYYYMM(event_date)
ORDER BY (event_date, category)
TTL event_date + INTERVAL 90 DAY;

-- Materialized view срабатывает на каждый INSERT в shop.events и пишет
-- результат блока в целевую таблицу — отдельного ETL-процесса не нужно.
CREATE MATERIALIZED VIEW IF NOT EXISTS shop.sales_daily_mv
TO shop.sales_daily
AS
SELECT
    event_date,
    category,
    countIf(event_type = 'purchase')                   AS orders,
    sumIf(quantity, event_type = 'purchase')           AS units,
    sumIf(amount, event_type = 'purchase')             AS revenue,
    sumIf(amount, event_type = 'refund')               AS refunds
FROM shop.events
GROUP BY event_date, category;

CREATE TABLE IF NOT EXISTS shop.funnel_daily
(
    event_date Date,
    event_type LowCardinality(String),
    sessions   AggregateFunction(uniq, UInt64)
)
ENGINE = AggregatingMergeTree
PARTITION BY toYYYYMM(event_date)
ORDER BY (event_date, event_type)
TTL event_date + INTERVAL 90 DAY;

CREATE MATERIALIZED VIEW IF NOT EXISTS shop.funnel_daily_mv
TO shop.funnel_daily
AS
SELECT
    event_date,
    event_type,
    uniqState(session_id) AS sessions
FROM shop.events
GROUP BY event_date, event_type;
