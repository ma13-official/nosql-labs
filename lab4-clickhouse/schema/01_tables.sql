-- Схема лабораторной №4: события интернет-магазина.
--
-- Одна широкая таблица событий (event sourcing): из неё считаются и выручка,
-- и воронка, и топ товаров. Денормализация (category/price в событии) выбрана
-- осознанно: аналитика читает миллионы строк, JOIN с каталогом на каждый
-- запрос стоил бы дороже, чем ~10 байт на строку.

CREATE DATABASE IF NOT EXISTS shop;

CREATE TABLE IF NOT EXISTS shop.events
(
    -- Время события с точностью до миллисекунды: нужно для графиков по часам
    -- и для сортировки внутри суток.
    event_time  DateTime64(3, 'UTC')                 CODEC(Delta, ZSTD(1)),
    -- День события: партиционирование и TTL. MATERIALIZED — не пишется
    -- генератором, считается при вставке.
    event_date  Date MATERIALIZED toDate(event_time),
    -- Тип события: всего пять значений, LowCardinality экономит память
    -- и ускоряет фильтры (словарь вместо строк).
    event_type  LowCardinality(String)               CODEC(ZSTD(3)),
    session_id  UInt64,
    user_id     UInt32,
    product_id  UInt32,
    category    LowCardinality(String)               CODEC(ZSTD(3)),
    device      LowCardinality(String)               CODEC(ZSTD(3)),
    channel     LowCardinality(String)               CODEC(ZSTD(3)),
    quantity    UInt8,
    -- Деньги — Decimal, а не Float: суммы не должны накапливать погрешность.
    price       Decimal(10, 2)                       CODEC(ZSTD(1)),
    amount      Decimal(12, 2)                       CODEC(ZSTD(1))
)
ENGINE = MergeTree
-- Партиция на сутки: запросы всегда ограничены диапазоном дат, а TTL
-- удаляет данные целыми партициями (дешёвая операция DROP PARTITION).
PARTITION BY toYYYYMMDD(event_time)
-- Ключ сортировки: сначала дата (самый частый фильтр), затем тип события
-- (второй по частоте фильтр), затем товар (GROUP BY / top-N) и время
-- (последний tie-breaker, порядок внутри группы).
ORDER BY (event_date, event_type, product_id, event_time)
-- Учебный стенд хранит 90 дней: старые партиции удаляются автоматически.
TTL event_date + INTERVAL 90 DAY
SETTINGS index_granularity = 8192;
