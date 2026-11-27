#!/usr/bin/env python3
"""Генератор потока событий интернет-магазина для лабораторной №4.

Пишет TSV в stdout (его читает clickhouse-client ... FORMAT TSV), статистику
и сводку — в stderr, чтобы не портить поток данных.

Модель поведения:
    * у каждого товара (1..10000) своя категория и своя цена — цена считается
      детерминированно из id, поэтому один товар всегда стоит одинаково;
    * сессия: 1-5 просмотров -> с вероятностью 0.28 корзина -> 0.55 из корзин
      доходят до оформления -> 0.72 оформлений заканчиваются покупкой;
    * 5 % покупок возвращаются (событие refund позже покупки);
    * трафик распределён по часам суток (вечерний пик), выходные на 25 %
      активнее будних дней;
    * последний день обрезается по текущему времени, чтобы в дашборд не
      попадали события из будущего.

Генератор без внешних зависимостей: только стандартная библиотека.

Пример:
    python3 events.py --days 7 --sessions-per-day 40000 --seed 2026 > events.tsv
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import random
import sys

# (категория, первый id, последний id, минимальная цена, максимальная цена)
CATEGORIES = [
    ("electronics", 1, 3000, 8000, 120000),
    ("books", 3001, 5000, 450, 2500),
    ("home", 5001, 7000, 1200, 25000),
    ("sport", 7001, 8200, 900, 30000),
    ("toys", 8201, 9200, 600, 12000),
    ("food", 9201, 10000, 150, 4000),
]

DEVICES = [("mobile", 62), ("desktop", 30), ("tablet", 8)]
CHANNELS = [("organic", 40), ("paid_search", 25), ("social", 18), ("email", 10), ("referral", 7)]

# Вес часа суток: ночью почти нет трафика, пик — 12-13 и 18-20.
HOUR_WEIGHTS = [1, 1, 1, 1, 1, 2, 3, 4, 6, 8, 9, 10, 11, 10, 9, 9, 10, 11, 12, 13, 11, 8, 5, 3]

VIEWS_PER_SESSION = [(1, 30), (2, 27), (3, 20), (4, 13), (5, 10)]
P_CART = 0.28
P_CHECKOUT = 0.55
P_PURCHASE = 0.72
P_REFUND = 0.05
USERS = 500_000


def weighted_choice(rng: random.Random, pairs):
    """Выбор значения по весам без построения кумулятивного списка."""
    total = sum(weight for _, weight in pairs)
    point = rng.uniform(0, total)
    upto = 0.0
    for value, weight in pairs:
        upto += weight
        if point <= upto:
            return value
    return pairs[-1][0]


class Catalog:
    """Каталог: id товара -> категория и цена (детерминированно)."""

    def __init__(self) -> None:
        self._price_cache: dict[int, tuple[str, float]] = {}

    def get(self, product_id: int) -> tuple[str, float]:
        cached = self._price_cache.get(product_id)
        if cached is not None:
            return cached
        for category, first, last, low, high in CATEGORIES:
            if first <= product_id <= last:
                # Цена зависит только от id: пересчёт не «прыгает» между прогонами.
                rng = random.Random(product_id)
                price = round(rng.uniform(low, high), 2)
                self._price_cache[product_id] = (category, price)
                return category, price
        raise ValueError(f"product_id вне каталога: {product_id}")


class RowWriter:
    """Буферизованная запись TSV: миллион строк без тысячи write-вызовов."""

    def __init__(self, stream, batch_size: int = 20_000) -> None:
        self.stream = stream
        self.batch_size = batch_size
        self.buffer: list[str] = []
        self.rows = 0

    def add(self, row: tuple) -> None:
        self.buffer.append("\t".join(row))
        self.rows += 1
        if len(self.buffer) >= self.batch_size:
            self.flush()

    def flush(self) -> None:
        if self.buffer:
            self.stream.write("\n".join(self.buffer))
            self.stream.write("\n")
            self.buffer.clear()


def format_time(moment: dt.datetime) -> str:
    """DateTime64(3): миллисекунды, UTC, без таймзоны."""
    return moment.strftime("%Y-%m-%d %H:%M:%S.") + f"{moment.microsecond // 1000:03d}"


def session_events(rng: random.Random, catalog: Catalog, when: dt.datetime, session_id: int):
    """Собирает события одной сессии: список кортежей для TSV."""
    user_id = rng.randint(1, USERS)
    device = weighted_choice(rng, DEVICES)
    channel = weighted_choice(rng, CHANNELS)

    def event(kind: str, product_id: int, quantity: int, moment: dt.datetime) -> tuple:
        category, price = catalog.get(product_id)
        amount = round(price * quantity, 2)
        return (
            format_time(moment),
            kind,
            str(session_id),
            str(user_id),
            str(product_id),
            category,
            device,
            channel,
            str(quantity),
            f"{price:.2f}",
            f"{amount:.2f}",
        )

    rows = []
    moment = when
    viewed = [rng.randint(1, 10_000) for _ in range(weighted_choice(rng, VIEWS_PER_SESSION))]
    for product_id in viewed:
        rows.append(event("view", product_id, 0, moment))
        # Между просмотрами проходит от 5 секунд до 2 минут.
        moment += dt.timedelta(seconds=rng.uniform(5, 120))

    if rng.random() < P_CART:
        product_id = rng.choice(viewed)
        quantity = rng.choice([1, 1, 1, 2, 2, 3])
        rows.append(event("add_to_cart", product_id, quantity, moment))
        moment += dt.timedelta(seconds=rng.uniform(10, 300))

        if rng.random() < P_CHECKOUT:
            rows.append(event("checkout", product_id, quantity, moment))
            moment += dt.timedelta(seconds=rng.uniform(20, 600))

            if rng.random() < P_PURCHASE:
                rows.append(event("purchase", product_id, quantity, moment))
                if rng.random() < P_REFUND:
                    # Возврат — через несколько часов, иногда на следующий день.
                    refund_at = moment + dt.timedelta(seconds=rng.uniform(1800, 86400))
                    rows.append(event("refund", product_id, quantity, refund_at))
    return rows


def build_day(rng: random.Random, catalog: Catalog, day: dt.date, sessions: int,
              day_index: int, now: dt.datetime) -> list[tuple]:
    """События за один день, отсортированные по времени."""
    all_rows: list[tuple] = []
    weekend = day.weekday() >= 5
    count = int(sessions * (1.25 if weekend else 1.0))

    for i in range(count):
        hour = weighted_choice(rng, [(h, w) for h, w in enumerate(HOUR_WEIGHTS)])
        when = dt.datetime.combine(
            day,
            dt.time(hour, rng.randrange(60), rng.randrange(60), rng.randrange(1_000_000)),
            tzinfo=dt.timezone.utc,
        )
        session_id = day_index * 1_000_000 + i
        all_rows.extend(session_events(rng, catalog, when, session_id))

    # Будущие события (для сегодняшнего дня) в аналитику не попадают.
    all_rows = [row for row in all_rows if row[0] <= format_time(now)]
    all_rows.sort(key=lambda row: row[0])
    return all_rows


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Генератор событий магазина (TSV в stdout)")
    parser.add_argument("--days", type=int, default=7)
    parser.add_argument("--sessions-per-day", type=int, default=40_000)
    parser.add_argument("--seed", type=int, default=2026)
    parser.add_argument("--date-end", help="последний день YYYY-MM-DD (по умолчанию сегодня, UTC)")
    args = parser.parse_args(argv)

    rng = random.Random(args.seed)
    catalog = Catalog()
    now = dt.datetime.now(dt.timezone.utc)
    last_day = dt.date.fromisoformat(args.date_end) if args.date_end else now.date()

    writer = RowWriter(sys.stdout)
    stats = {
        "days": args.days,
        "seed": args.seed,
        "date_from": (last_day - dt.timedelta(days=args.days - 1)).isoformat(),
        "date_to": last_day.isoformat(),
        "sessions": 0,
        "events": 0,
        "purchases": 0,
        "refunds": 0,
        "revenue": 0.0,
    }

    for day_index in range(args.days):
        day = last_day - dt.timedelta(days=args.days - 1 - day_index)
        rows = build_day(rng, catalog, day, args.sessions_per_day, day_index, now)
        for row in rows:
            writer.add(row)
            kind = row[1]
            if kind == "purchase":
                stats["purchases"] += 1
                stats["revenue"] += float(row[10])
            elif kind == "refund":
                stats["refunds"] += 1
        stats["sessions"] += len({row[2] for row in rows})
        stats["events"] += len(rows)
        print(f"[generator] {day}: {len(rows)} событий", file=sys.stderr, flush=True)

    writer.flush()
    stats["revenue"] = round(stats["revenue"], 2)
    print(json.dumps(stats, ensure_ascii=False), file=sys.stderr, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
