# NoSQL — лабораторные работы (осень 2026)

Репозиторий с лабораторными работами по эксплуатации NoSQL-систем.
Каждая работа живёт в отдельной папке и отдельной ветке; сдача — через Pull Request.

| № | Тема | Папка | Ветка | Статус |
|---|------|-------|-------|--------|
| 1 | Эксплуатация MongoDB | [`lab1-mongodb/`](lab1-mongodb/README.md) | `lab1-mongodb` | готово |
| 2 | Эксплуатация OpenSearch 3.8 | [`lab2-opensearch/`](lab2-opensearch/README.md) | `lab2-opensearch` | готово |
| 3 | Эксплуатация Redis | [`lab3-redis/`](lab3-redis/README.md) | `lab3-redis` | готово |
| 4 | Эксплуатация ClickHouse | [`lab4-clickhouse/`](lab4-clickhouse/README.md) | `lab4-clickhouse` | готово |

## Правила оформления

- Ветка создаётся от `main` и содержит только одну лабораторную.
- Код, конфиги и отчёт лежат в папке работы.
- В отчёте есть чек-лист требований, команды запуска, результаты прогона и скриншоты.
- Ветка сливается в `main` только через PR после проверки.

## Лабораторная №1

Полное описание, архитектура, скрипты и доказательства прогона:
[`lab1-mongodb/README.md`](lab1-mongodb/README.md).

Быстрый старт на чистой Ubuntu 22.04/24.04:

```bash
git switch lab1-mongodb
cd lab1-mongodb
cp .env.example .env
sudo ./scripts/run_all.sh
```

После прогона Grafana доступна на `http://<host>:3000`, Prometheus — на `http://<host>:9090`.

## Лабораторная №2

Полное описание, архитектура, скрипты и доказательства прогона:
[`lab2-opensearch/README.md`](lab2-opensearch/README.md).

Быстрый старт на чистой Ubuntu 22.04/24.04:

```bash
git switch lab2-opensearch
cd lab2-opensearch
cp .env.example .env
sudo ./scripts/run_all.sh
```

После прогона OpenSearch REST — `https://<host>:9200`, OpenSearch Dashboards —
`https://<host>:5601`, Grafana — `http://<host>:3000`, Prometheus — `http://<host>:9090`.

## Лабораторная №3

Полное описание, архитектура, скрипты и доказательства прогона:
[`lab3-redis/README.md`](lab3-redis/README.md).

Сценарий: кэширование каталога PostgreSQL в Redis (cache-aside),
primary + replica + Sentinel, нагрузочный тест и дашборд Grafana.

Быстрый старт на чистой Ubuntu 22.04/24.04:

```bash
git switch lab3-redis
cd lab3-redis
cp .env.example .env
sudo ./scripts/run_all.sh
```

После прогона приложение — `http://<host>:8000`, Prometheus —
`http://<host>:9090`, Grafana — `http://<host>:3000`.

## Лабораторная №4

Полное описание, архитектура, скрипты и доказательства прогона:
[`lab4-clickhouse/README.md`](lab4-clickhouse/README.md).

Сценарий: бизнес-аналитика интернет-магазина — поток событий (view / add_to_cart /
checkout / purchase / refund) в ClickHouse, две materialized view
(`SummingMergeTree` и `AggregatingMergeTree`), дашборд Grafana на 12 панелей.

Быстрый старт на чистой Ubuntu 22.04/24.04:

```bash
git switch lab4-clickhouse
cd lab4-clickhouse
cp .env.example .env
sudo ./scripts/run_all.sh
```

После прогона приложение-витрина — `http://<host>:3000` (Grafana, дашборд
«Лаба 4 — Аналитика магазина»); ClickHouse слушает только localhost.
