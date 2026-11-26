#!/usr/bin/env python3
"""Лабораторная №3: сервис кэширования каталога PostgreSQL в Redis.

Схема cache-aside (GET /products/{id}):
    1. попытка прочитать Redis-ключ product:{id};
    2. попадание — JSON отдаётся из кэша, PostgreSQL не трогается;
    3. промах — SELECT из PostgreSQL, результат кладётся в Redis с TTL;
    4. Redis недоступен (например, во время failover Sentinel) — ошибка
       кэша не роняет запрос: данные читаются из PostgreSQL, а ошибка
       считается в cache_lookups_total{result="error"}.

Метрики на /metrics: HTTP-трафик (prometheus-fastapi-instrumentator),
статусы кэша, время обращений к Redis, ошибки записи в кэш.
"""

import asyncio
import json
from contextlib import asynccontextmanager
import os
import threading
import time

import psycopg2
import psycopg2.pool
from fastapi import FastAPI, HTTPException, Query, Response
from fastapi.responses import JSONResponse
from prometheus_client import Counter, Histogram
from prometheus_fastapi_instrumentator import Instrumentator
from redis.exceptions import RedisError
from redis.sentinel import Sentinel
from redis.asyncio.sentinel import Sentinel as AsyncSentinel

# ---------- Конфигурация (systemd EnvironmentFile=/etc/lab3-redis/app.env) ----------
PG_DSN = os.environ["PG_DSN"]
SENTINEL_HOSTS = [
    (host, int(port))
    for host, port in (
        entry.rsplit(":", 1) for entry in os.environ["SENTINEL_HOSTS"].split(",")
    )
]
SENTINEL_PASSWORD = os.environ["SENTINEL_PASSWORD"]
MASTER_NAME = os.environ.get("MASTER_NAME", "mymaster")
REDIS_USER = os.environ.get("REDIS_USER", "app")
REDIS_PASSWORD = os.environ["REDIS_PASSWORD"]
CACHE_TTL_PRODUCT = int(os.environ.get("CACHE_TTL_PRODUCT", "300"))
CACHE_TTL_LIST = int(os.environ.get("CACHE_TTL_LIST", "60"))

# ---------- Метрики ----------
CACHE_LOOKUPS = Counter(
    "cache_lookups_total",
    "Обращения к кэшу каталога",
    ["result"],  # hit | miss | error
)
CACHE_SET_ERRORS = Counter(
    "cache_set_errors_total",
    "Неудачные записи в кэш (ответ из PostgreSQL всё равно отдан)",
)
CACHE_SECONDS = Histogram(
    "cache_lookup_seconds",
    "Время обращения к Redis, секунды",
    ["operation"],  # get | set
)
DB_QUERY_SECONDS = Histogram(
    "db_query_seconds",
    "Время выполнения запроса к PostgreSQL, секунды",
    ["operation"],  # product | list
)

# ---------- Соединения ----------
# PostgreSQL обслуживает только промахи кэша: блокирующие SELECT вынесены
# через asyncio.to_thread. Сохраняем 48 соединений, чтобы не пересоздавать
# TCP/SCRAM-соединения при каждом возврате в пул.
pool = psycopg2.pool.ThreadedConnectionPool(minconn=48, maxconn=64, dsn=PG_DSN)

sentinel = Sentinel(
    SENTINEL_HOSTS,
    sentinel_kwargs={
        "password": SENTINEL_PASSWORD,
        "socket_timeout": 0.3,
        "socket_connect_timeout": 0.3,
    },
    username=REDIS_USER,
    password=REDIS_PASSWORD,
    socket_timeout=0.3,
    socket_connect_timeout=0.3,
    health_check_interval=30,
)

# Синхронный клиент нужен только healthz. HTTP-маршруты каталога используют
# отдельный асинхронный пул Sentinel и не занимают поток на попадании в кэш.
_redis_client = None
_redis_client_lock = threading.Lock()

_async_sentinel = None
_async_client = None

def async_redis_client():
    # Вызывается только из одного event loop Uvicorn; пул разделяется запросами.
    global _async_sentinel, _async_client
    if _async_client is None:
        _async_sentinel = AsyncSentinel(
            SENTINEL_HOSTS,
            sentinel_kwargs={"password": SENTINEL_PASSWORD, "socket_timeout": 0.3, "socket_connect_timeout": 0.3},
            username=REDIS_USER, password=REDIS_PASSWORD,
            socket_timeout=0.3, socket_connect_timeout=0.3, health_check_interval=30,
        )
        _async_client = _async_sentinel.master_for(MASTER_NAME)
    return _async_client

@asynccontextmanager
async def lifespan(application):
    yield
    if _async_client is not None:
        await _async_client.aclose()
    if _async_sentinel is not None:
        for client in _async_sentinel.sentinels:
            await client.aclose()
    if _redis_client is not None:
        _redis_client.close()
    sentinel.close()
    pool.closeall()

app = FastAPI(title="Лаба 3 — кэш каталога", version="1.1", lifespan=lifespan)


def redis_client():
    """Клиент текущего master'а (создаётся лениво, один раз на процесс)."""
    global _redis_client
    if _redis_client is None:
        with _redis_client_lock:
            if _redis_client is None:
                _redis_client = sentinel.master_for(MASTER_NAME)
    return _redis_client


async def cache_get(key):
    """(значение, результат): (bytes|None, hit|miss|error)."""
    t0 = time.perf_counter()
    try:
        value = await async_redis_client().get(key)
        result = "hit" if value is not None else "miss"
    except RedisError:
        value, result = None, "error"
    finally:
        CACHE_SECONDS.labels("get").observe(time.perf_counter() - t0)
    CACHE_LOOKUPS.labels(result).inc()
    return value, result


async def cache_set(key, value, ttl):
    t0 = time.perf_counter()
    try:
        await async_redis_client().set(key, value, ex=ttl)
    except RedisError:
        CACHE_SET_ERRORS.inc()
    finally:
        CACHE_SECONDS.labels("set").observe(time.perf_counter() - t0)


def fetch_product(product_id):
    conn = pool.getconn()
    try:
        t0 = time.perf_counter()
        with conn.cursor() as cur:
            cur.execute(
                "SELECT id, sku, name, category, price::text, description "
                "FROM products WHERE id = %s",
                (product_id,),
            )
            row = cur.fetchone()
        DB_QUERY_SECONDS.labels("product").observe(time.perf_counter() - t0)
        if row is None:
            return None
        pid, sku, name, category, price, description = row
        return {
            "id": pid,
            "sku": sku,
            "name": name,
            "category": category,
            "price": price,
            "description": description,
        }
    finally:
        conn.rollback()
        pool.putconn(conn)


def fetch_list(category, limit):
    conn = pool.getconn()
    try:
        t0 = time.perf_counter()
        with conn.cursor() as cur:
            if category == "all":
                cur.execute(
                    "SELECT id, sku, name, category, price::text FROM products "
                    "ORDER BY id LIMIT %s",
                    (limit,),
                )
            else:
                cur.execute(
                    "SELECT id, sku, name, category, price::text FROM products "
                    "WHERE category = %s ORDER BY id LIMIT %s",
                    (category, limit),
                )
            rows = [
                {"id": r[0], "sku": r[1], "name": r[2], "category": r[3], "price": r[4]}
                for r in cur.fetchall()
            ]
        DB_QUERY_SECONDS.labels("list").observe(time.perf_counter() - t0)
        return rows
    finally:
        conn.rollback()
        pool.putconn(conn)


@app.get("/products/{product_id}")
async def get_product(product_id: int):
    key = f"product:{product_id}"
    value, result = await cache_get(key)
    if result == "hit":
        return Response(content=value, media_type="application/json")

    row = await asyncio.to_thread(fetch_product, product_id)
    if row is None:
        raise HTTPException(status_code=404, detail="product not found")
    payload = json.dumps(row, ensure_ascii=False)
    await cache_set(key, payload, CACHE_TTL_PRODUCT)
    return Response(content=payload, media_type="application/json")


@app.get("/products")
async def list_products(
    category: str = Query(default="all", max_length=32),
    limit: int = Query(default=50, ge=1, le=200),
):
    key = f"products:list:{category}:{limit}"
    value, result = await cache_get(key)
    if result == "hit":
        return Response(content=value, media_type="application/json")

    payload = json.dumps(await asyncio.to_thread(fetch_list, category, limit), ensure_ascii=False)
    await cache_set(key, payload, CACHE_TTL_LIST)
    return Response(content=payload, media_type="application/json")


@app.get("/healthz")
def healthz():
    """Честное состояние зависимостей: во время failover Redis будет error."""
    checks = {}
    try:
        checks["redis"] = "ok" if redis_client().ping() else "error"
    except RedisError as exc:
        checks["redis"] = f"error: {type(exc).__name__}"
    try:
        conn = pool.getconn()
        try:
            with conn.cursor() as cur:
                cur.execute("SELECT 1")
                cur.fetchone()
            checks["postgres"] = "ok"
        finally:
            conn.rollback()
            pool.putconn(conn)
    except psycopg2.Error as exc:
        checks["postgres"] = f"error: {type(exc).__name__}"
    healthy = all(v == "ok" for v in checks.values())
    return JSONResponse(status_code=200 if healthy else 503, content=checks)


# HTTP-метрики: инструментировать в самом конце, чтобы обернуть все маршруты.
Instrumentator().add().instrument(app).expose(app, endpoint="/metrics")
