# NoSQL — лабораторные работы (осень 2026)

Репозиторий с лабораторными работами по эксплуатации NoSQL-систем.
Каждая работа живёт в отдельной папке и отдельной ветке; сдача — через Pull Request.

| № | Тема | Папка | Ветка | Статус |
|---|------|-------|-------|--------|
| 1 | Эксплуатация MongoDB | [`lab1-mongodb/`](lab1-mongodb/README.md) | `lab1-mongodb` | готово |
| 2 | Эксплуатация OpenSearch 3.8 | [`lab2-opensearch/`](lab2-opensearch/README.md) | `lab2-opensearch` | готово |
| 3 | Эксплуатация Redis | [`lab3-redis/`](lab3-redis/README.md) | `lab3-redis` | готово |
| 4 | Эксплуатация ClickHouse | [`lab4-clickhouse/`](lab4-clickhouse/README.md) | `lab4-clickhouse` | готово |
| 5 | Эксплуатация Neo4j (антифрод) | `lab5-neo4j/` | `lab5-neo4j` | готово |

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

## Лабораторная №5

Полное описание, архитектура, скрипты и доказательства прогона:
[`lab5-neo4j/README.md`](lab5-neo4j/README.md).

Сценарий: антифрод-анализ интернет-магазина на графовой базе Neo4j.
По истории заказов, карт, устройств и IP-адресов находим кольса мошенничества — группы аккаунтов, связанных общими платёжными атрибутами и имеющих аномальную долю chargeback.

Быстрый старт на чистой Ubuntu 22.04/24.04 (arm64/amd64):

```bash
git switch lab5-neo4j
cd lab5-neo4j
cp .env.example .env
sudo ./scripts/run_all.sh
```

После прогона антифрод-витрина доступна через Grafana по адресу `http://<host>:3000`
(default логин/пароль: admin / Lab_Grafana_2026 из .env).

Сценарий из методички:
1. Выбрано направление: графовая база данных (Neo4j 2026.10.0 Community).
2. Сценарий: антифрод — поиск колец мошенничества в платежах магазина.
3. Обоснование выбора технологии: графовые базы позволяют находить скрытые связи между аккаунтами, картами и устройствами, что невозможно в реляционных БД без сложных JOINs.
4. Развернуто Neo4j Community с APOC, нативный экспортер метрик Prometheus, дашборд Grafana.
5. Схема графа: User, Card, Device, Purchase, Chargeback, FraudRing узлы и соответствующие ребра.
6. Данные: синтетический набор 40 000 учетных записей, 150 коль мошенничества, 30 дней наблюдения.
7. Показатели: количество узлов/ребер, FraudRing риск-очки, активность по часам, топ-Device-сетworks.
8. Нагрузочное тестирование: Cypher-запросы производительности (MATCH с фильтрами, пути поиска).
9. Мониторинг:Prometheus + Grafana — метрики памятиheap, открытых транзакций, uptime; дашборд uid neo4j-lab5.

Структура скриптов (6 этапов, идемпотентны):

| Этап | Скрипт | Что делает |
|------|--------|------------|
| 1/6 | `01_bootstrap.sh` | Java 21, Neo4j 2026.10.0 из тárбола, APOC core, systemd-юнит, Prometheus + Grafana |
| 2/6 | `02_neo4j.sh` | Пользователи (neo4j/admin, antifraud/app), базы данных, схема графа, APOC permissions, CSV-выгрузка |
| 3/6 | `03_exporter.sh` | Python-экспортер метрик из JMX-beans Neo4j в Prometheus-формате на порту 9104 |
| 4/6 | `04_prometheus.sh` | Установка Prometheus 3.15.0, конфиг scrape_job neo4j-exporter |
| 5/6 | `05_grafana.sh` | Плагин grafana-clickhouse-datasource (адаптер), provisioning источника neo4j, дашборд uid neo4j-lab5 |
| 6/6 | `06_bench.sh` | Нагрузочное тестирование Cypher-запросов, сбор метрик, анализ результатов |

Полные логи прогона — в `evidence/`, сводка — в `evidence/analytics.txt`.

Ограничения:
- Neo4j Community Edition: нет встроенного Prometheus-эндпоинта (используется пользовательский exporter), нет процедур `dbms.listDatabases` / `dbms.showDatabases` в версии 2026.10.0.
- Один узел: репликация и HA не развертываются.
- Данные синтетические: генератор воспроизводим (seed), не отражает реальных аномалий.

Если хотите запустить lab 5 на своей VM, см. инструкции в [`lab5-neo4j/README.md`](lab5-neo4j/README.md).