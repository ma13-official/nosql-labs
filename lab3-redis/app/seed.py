#!/usr/bin/env python3
"""Наполнение PostgreSQL учебным каталогом: 10 000 товаров в 6 категориях.

Идемпотентно: если таблица уже содержит товары, повторный запуск ничего
не меняет. Вставка одной транзакцией — при сбое не остаётся половины данных.
"""

import os
import random

import psycopg2

DSN = os.environ["PG_DSN"]
TOTAL = int(os.environ.get("PRODUCT_COUNT", "10000"))

CATEGORIES = [
    ("electronics", "Электроника"),
    ("books", "Книги"),
    ("home", "Дом и сад"),
    ("sport", "Спорт"),
    ("toys", "Игрушки"),
    ("food", "Продукты"),
]


def main():
    random.seed(2026)
    conn = psycopg2.connect(DSN)
    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                CREATE TABLE IF NOT EXISTS products (
                    id          serial PRIMARY KEY,
                    sku         text NOT NULL UNIQUE,
                    name        text NOT NULL,
                    category    text NOT NULL,
                    price       numeric(10, 2) NOT NULL,
                    description text NOT NULL,
                    created_at  timestamptz NOT NULL DEFAULT now()
                )
                """
            )
            cur.execute(
                "CREATE INDEX IF NOT EXISTS products_category_idx "
                "ON products (category)"
            )
            cur.execute("SELECT count(*) FROM products")
            have = cur.fetchone()[0]
            if have >= TOTAL:
                print(f"каталог уже содержит {have} товаров — наполнение пропущено")
                conn.rollback()
                return

            rows = []
            for i in range(1, TOTAL + 1):
                cat_key, cat_name = CATEGORIES[(i - 1) % len(CATEGORIES)]
                rows.append(
                    (
                        f"SKU-{i:06d}",
                        f"{cat_name}: товар №{i}",
                        cat_key,
                        round(random.uniform(100, 50000), 2),
                        f"Описание товара №{i} категории «{cat_name}». "
                        "Учебный каталог лабораторной №3 (Redis).",
                    )
                )
            cur.executemany(
                "INSERT INTO products (sku, name, category, price, description) "
                "VALUES (%s, %s, %s, %s, %s)",
                rows,
            )
        conn.commit()
        with conn.cursor() as cur:
            cur.execute("SELECT count(*), min(id), max(id) FROM products")
            total, lo, hi = cur.fetchone()
        print(f"каталог: {total} товаров (id {lo}..{hi}), категорий: {len(CATEGORIES)}")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
