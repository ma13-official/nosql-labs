# Лабораторная работа №3. Эксплуатация Redis

Сервис кэширования каталога PostgreSQL в Redis: primary + replica под
управлением Sentinel (автоматический failover), ACL-пользователи,
персистентность AOF + RDB, нагрузочное тестирование wrk, мониторинг
redis_exporter → Prometheus → Grafana с дашбордом.

Всё развёртывается скриптами без Docker на чистой Ubuntu 22.04/24.04
(проверено на Ubuntu 24.04, arm64).

## Содержание

- [Задание и выбранный сценарий](#задание-и-выбранный-сценарий)
- [Чек-лист требований](#чек-лист-требований)
- [Задача и требования к системе](#задача-и-требования-к-системе)
- [Архитектурная схема](#архитектурная-схема)
- [Быстрый старт](#быстрый-старт)
- [Состав стенда](#состав-стенда)
- [Этапы прогона](#этапы-прогона)
- [Результаты нагрузочного тестирования](#результаты-нагрузочного-тестирования)
- [Отказ и восстановление](#отказ-и-восстановление)
- [Мониторинг и дашборд](#мониторинг-и-дашборд)
- [Доказательства прогона](#доказательства-прогона)
- [Находки при отладке](#находки-при-отладке)
- [Ограничения](#ограничения)

## Задание и выбранный сценарий

Из задания (лабораторная №3):

> Разработайте и разверните сервис, использующий Redis для решения
> практической задачи. Выберите один из сценариев: 1) кэширование данных
> основной БД; 2) хранение пользовательских сессий; 3) обмен сообщениями
> через Pub/Sub; 4) ограничение частоты запросов (Rate Limiter).
>
> Порядок выполнения: выбрать сценарий и предметную область; описать
> решаемую задачу и требования; подготовить архитектурную схему; развернуть
> Redis и необходимые компоненты; реализовать минимально работающее
> приложение; провести нагрузочное тестирование; настроить мониторинг Redis
> и приложения; создать дашборд с метриками.

**Выбран сценарий 1 — «Кэширование данных основной БД».**

Предметная область: каталог товаров интернет-магазина — 10 000 товаров
в 6 категориях в PostgreSQL (`shop.products`). Redis работает по схеме
cache-aside: чтение сначала идёт в Redis, при промахе — SELECT из
PostgreSQL и запись результата в Redis с TTL 300 с.

Сценарий выбран потому, что именно кэширование даёт измеримый эффект
на каждой метрике задания: hit ratio и обращения к СУБД, вытеснение
ключей при нехватке памяти, поведение сервиса при отказе кэша и
сравнение «холодный / прогретый» при нагрузочном тестировании.

## Чек-лист требований

| № | Требование задания | Как закрыто | Проверка |
|---|--------------------|-------------|----------|
| 1 | Выбрать сценарий и предметную область | Сценарий «кэширование данных основной БД», каталог интернет-магазина | §«Задание и выбранный сценарий» |
| 2 | Описать задачу и требования к системе | Раздел [«Задача и требования к системе»](#задача-и-требования-к-системе) | — |
| 3 | Подготовить архитектурную схему | Раздел [«Архитектурная схема»](#архитектурная-схема) (Mermaid) | — |
| 4 | Развернуть Redis и необходимые компоненты | [`scripts/01_bootstrap.sh`](scripts/01_bootstrap.sh), [`02_redis.sh`](scripts/02_redis.sh): primary + replica + 3 Sentinel, PostgreSQL, Prometheus, Grafana | [stage-02](evidence/stage-02-redis.txt): PONG, `link up`, кворум, `num-slaves=1`, AOF+RDB, `allkeys-lru` |
| 5 | Реализовать минимально работающее приложение | [`app/main.py`](app/main.py): FastAPI, cache-aside, `/products/{id}`, `/products`, `/healthz`, `/metrics` | [stage-03](evidence/stage-03-app.txt): 1-й запрос — промах, 2-й — попадание, ACL `NOPERM`, 404 |
| 6 | Провести нагрузочное тестирование | [`scripts/05_loadtest.sh`](scripts/05_loadtest.sh) + [`loadtest/bench.lua`](loadtest/bench.lua): холодный / прогретый / всплеск | [loadtest.txt](evidence/loadtest.txt): таблица фаз, 0 отказов |
| 7 | Настроить мониторинг Redis и приложения | [`scripts/04_monitoring.sh`](scripts/04_monitoring.sh): 3× redis_exporter + `/metrics` приложения → Prometheus | [stage-04](evidence/stage-04-monitoring.txt): 4 цели `up == 1` |
| 8 | Создать дашборд с метриками состояния и производительности | [`dashboards/redis-lab3.json`](dashboards/redis-lab3.json) — 20 панелей, provisioning в Grafana | [stage-04](evidence/stage-04-monitoring.txt): дашборд отдан; экспорт — [grafana-dashboard.json](evidence/grafana-dashboard.json) |

## Задача и требования к системе

**Задача.** Отдавать каталог товаров по HTTP с минимальной задержкой и без
нагрузки на PostgreSQL при повторяющихся запросах, переживать отказ
хранилища кэша без отказа в обслуживании.

**Требования:**

- *Функциональные:* `GET /products/{id}` (кэшируется, TTL 300 с),
  `GET /products?category=&limit=` (списки, TTL 60 с), `404` для
  отсутствующего товара, `GET /healthz` с честным состоянием зависимостей,
  `GET /metrics` для Prometheus.
- *Производительность:* ≥ 4000 запросов/с на 20 соединениях, p99 ≤ 15 мс
  в штатном режиме; в прогретом режиме hit ratio ≥ 99 %.
- *Отказоустойчивость:* автоматический failover ≤ 15 с после остановки
  primary; за весь сценарий — 0 ответов 5xx; пока Redis недоступен,
  сервис продолжает отдавать данные из PostgreSQL (деградация, а не отказ).
- *Ресурсные:* лимит памяти 256 МБ с политикой `allkeys-lru`, TTL у всех
  кэшируемых ключей; при 10 000 ключей вытеснений нет (проверяется тестом).
- *Безопасность:* `default`-пользователь Redis отключён; приложение
  работает только через ACL-пользователя `app` с доступом к ключам
  `product:*` и `products:list:*`; администрирование — отдельным
  `labadmin`; у Sentinel — `requirepass`; пароли в `.env` (не в git).
- *Эксплуатация:* всё под systemd, включено в автозапуск; скрипты
  идемпотентны, этапы перезапускаются по отдельности.
- *Наблюдаемость:* метрики Redis (3 инстанса + Sentinel), метрики
  приложения (HTTP, кэш, доступ к хранилищам), единый дашборд Grafana.

## Архитектурная схема

```mermaid
flowchart LR
    C["Клиент: wrk, curl"] -->|"GET /products/{id}"| APP["FastAPI :8000<br/>uvicorn, cache-aside"]
    APP -->|"GET / SET product:id<br/>TTL 300 с"| R1["Redis primary :6379<br/>256 МБ, allkeys-lru<br/>AOF + RDB, ACL"]
    R1 -->|"репликация"| R2["Redis replica :6380<br/>read-only"]
    S1["Sentinel :26379"] --- S2["Sentinel :26380"] --- S3["Sentinel :26381"]
    S1 -. "наблюдение, кворум 2/3,<br/>автовыбор за ~5-10 с" .-> R1
    APP -->|"промах: SELECT"| PG[("PostgreSQL 16<br/>shop.products<br/>10 000 товаров")]
    E1["redis_exporter :9121"] -.-> R1
    E2["redis_exporter :9122"] -.-> R2
    E3["redis_exporter :9123"] -.-> S1
    APP -->|"/metrics :8000"| P["Prometheus :9090"]
    E1 --> P
    E2 --> P
    E3 --> P
    P --> G["Grafana :3000<br/>дашборд redis-lab3"]
```

**Порты:** `6379` primary, `6380` replica, `26379-26381` Sentinel,
`8000` приложение, `5432` PostgreSQL, `9121-9123` redis_exporter,
`9090` Prometheus, `3000` Grafana. Все адреса — localhost, наружу
открыты только порты веб-интерфейсов стенда.

**Поток данных:** запрос → попытка `GET product:{id}` в Redis →
попадание: JSON из кэша; промах: `SELECT` из PostgreSQL → `SET` с TTL →
ответ. Redis недоступен: ошибка кэша считается в метриках, ответ
формируется из PostgreSQL, `5xx` не возникает.

## Быстрый старт

```bash
git switch lab3-redis
cd lab3-redis
cp .env.example .env          # при необходимости поменяйте пароли
sudo ./scripts/run_all.sh     # все 6 этапов подряд, логи в evidence/
```

После прогона (адрес стенда, например `192.168.139.179`):

- приложение: `http://<host>:8000/products/1`
- Prometheus: `http://<host>:9090`
- Grafana: `http://<host>:3000` (`admin` / `Lab_Grafana_2026` из `.env`),
  дашборд «Лаба 3 — Redis и сервис кэширования»

```bash
curl http://127.0.0.1:8000/healthz                  # {"redis":"ok","postgres":"ok"}
curl http://127.0.0.1:8000/products/42              # сначала промах, потом попадание
curl -s http://127.0.0.1:8000/metrics | grep cache_lookups_total
```

Пошаговый запуск (этапы идемпотентны):

```bash
sudo ./scripts/01_bootstrap.sh
sudo ./scripts/02_redis.sh
sudo ./scripts/03_app.sh
sudo ./scripts/04_monitoring.sh
sudo ./scripts/05_loadtest.sh   # ~1 мин
sudo ./scripts/06_failover.sh   # ~1.5 мин, меняет и возвращает топологию
```

## Состав стенда

| Компонент | Версия | Источник |
|-----------|--------|----------|
| Ubuntu (VM) | 24.04 noble, arm64 | OrbStack |
| Redis | 7.0.15 | пакет дистрибутива `redis-server` |
| PostgreSQL | 16.15 | пакет дистрибутива |
| Python / приложение | 3.12.3, FastAPI 0.161.1, uvicorn 0.54.0, redis-py 8.1.0, psycopg2 2.9.13 | [`app/requirements.txt`](app/requirements.txt) (версии зафиксированы) |
| wrk | 4.1.0 | пакет дистрибутива |
| redis_exporter | 1.95.0 | GitHub Releases |
| Prometheus | 3.15.0 | GitHub Releases |
| Grafana | 13.2.4 | dl.grafana.com |

## Этапы прогона

| Этап | Скрипт | Что делает |
|------|--------|------------|
| 1/6 | [`01_bootstrap.sh`](scripts/01_bootstrap.sh) | Пакеты (Redis, PostgreSQL, wrk, Python), каталоги, redis_exporter, Prometheus, Grafana |
| 2/6 | [`02_redis.sh`](scripts/02_redis.sh) | Рендер конфигов ([`redis/`](redis/)), 5 systemd-юнитов, проверка топологии: репликация, кворум, AOF+RDB, ACL, TTL |
| 3/6 | [`03_app.sh`](scripts/03_app.sh) | Роль и база PostgreSQL, наполнение каталога (10 000 товаров), venv, юнит `lab3-app`, проверка cache-aside и ACL |
| 4/6 | [`04_monitoring.sh`](scripts/04_monitoring.sh) | Три экземпляра redis_exporter, [`prometheus/prometheus.yml`](prometheus/prometheus.yml), Grafana с provisioning дашборда |
| 5/6 | [`05_loadtest.sh`](scripts/05_loadtest.sh) | Три фазы wrk (холодный / прогретый / всплеск), проверки hit ratio, отказов и вытеснений, отчёт в [loadtest.txt](evidence/loadtest.txt) |
| 6/6 | [`06_failover.sh`](scripts/06_failover.sh) | Остановка primary под нагрузкой, выборы Sentinel, возврат узла репликой, управляемый failback, отчёт в [failover.txt](evidence/failover.txt) |

Порядок важен: 03 ждёт Redis из 02, 04 — приложение из 03, 05/06 требуют
мониторинг для фиксации метрик. `run_all.sh` останавливается на первом
сбое и сохраняет лог этапа в `evidence/stage-NN-*.txt`.

## Результаты нагрузочного тестирования

Прогон от 2026-10-23T08:51Z (`wrk -t1`, обход `id 1..10000` по кругу,
20 соединений; полный вывод — [evidence/loadtest.txt](evidence/loadtest.txt)):

| Фаза | Запросов | RPS | avg | p99 | hit ratio | Отказы |
|------|----------|-----|-----|-----|-----------|--------|
| Холодный кэш (после `FLUSHDB`, 12 с) | 52 260 | 4352.8 | 4.69 мс | 12.95 мс | 80.9 % | 0 |
| Прогретый кэш (30 с) | 145 518 | 4843.7 | 4.27 мс | 13.26 мс | **100 %** | 0 |
| Всплеск, 100 соединений (10 с) | 43 136 | 4309.9 | 23.69 мс | 65.52 мс | 100 % | 0 |

Что показывает тест:

- **Холодная фаза:** ровно **10 000 промахов** — каждый товар один раз
  прочитан из PostgreSQL, дальше обход циклически попадает в кэш
  (hit ratio фазы 80.9 %, первые ~2.3 с — чистые промахи).
- **Прогретая фаза:** **0 обращений к PostgreSQL** — 145 538 попаданий
  подряд, hit ratio 100 % (порог 90 % пройден скриптом).
- **Всплеск в 100 соединений:** RPS не падает (4309 против 4843),
  растёт только очередь (avg 23.7 мс — лимит threadpool в 40 потоков),
  не-2xx и ошибок сокетов — 0.
- За весь тест: HTTP 5xx — 0, ошибок чтения/записи кэша — 0,
  вытеснений (`evicted_keys`) — 0 при 10 000 ключах и лимите 256 МБ;
  `INFO stats`: `keyspace_hits +231 055`, `keyspace_misses +10 000`.
- Время доступа под нагрузкой (wall-clock, включая ожидание GIL в
  CPython): Redis GET — 0.898 мс, PostgreSQL SELECT — 0.655 мс. Сравнение
  не в пользу кэша только потому, что PostgreSQL работает на том же хосте
  с горячим буферным кэшем; основной эффект кэша здесь — **снятие
  нагрузки с СУБД** (10 000 → 0 обращений) и предсказуемая задержка
  без похода по TCP в СУБД.
- Справочно: последовательный замер без нагрузки — Redis GET ≈ 0.02 мс,
  SELECT ≈ 0.02 мс (оба слоя быстры на локальном хосте).

## Отказ и восстановление

Сценарий [`06_failover.sh`](scripts/06_failover.sh), хронология из
[evidence/failover.txt](evidence/failover.txt):

1. `08:51:52Z` — `systemctl stop redis-lab3-primary`; одновременно
   запущен wrk на 20 с (окно выборов перекрыто нагрузкой).
2. `08:52:00Z` — **через 8 с** Sentinel объявил master'ом replica
   (`down-after` 5 с + выборы, кворум 2 из 3): `127.0.0.1:6380`.
3. За 20 с окна: **77 135 запросов, не-2xx — 0, ошибок сокетов — 0**;
   в окне отказа 9 730 чтений кэша вернули ошибку и ушли в PostgreSQL,
   9 722 записи в кэш не состоялись — это штатная деградация;
   **HTTP 5xx за весь сценарий — 0**.
4. Остановленный primary поднят обратно как реплика нового master'а
   (`REPLICAOF`, `link=up`); на `:6380` записан ключ `failover:demo`.
5. `08:52:59Z` — `SENTINEL FAILOVER mymaster`: управляемый возврат
   `:6379` в роль master'а, `:6380` снова slave (`link=up`).
6. Ключ `failover:demo` после возврата отсутствует (`GET` → `nil`) —
   наглядная демонстрация асинхронной репликации: данные, записанные
   во время mastership'а реплики, теряются. Для кэша это приемлемо —
   значение пересоздаётся из PostgreSQL при следующем запросе.
7. Финальные проверки: `healthz` 200, `GET /products/1` 200, у master'а
   1 реплика, Sentinel видит остальные 2 — топология идентична исходной.

Момент перехода виден на дашборде: ступенька
`redis_sentinel_master_config_epoch` и падение `redis_up` у primary
(метки времени шагов 1–5).

## Мониторинг и дашборд

**Источники метрик** ([`prometheus/prometheus.yml`](prometheus/prometheus.yml),
4 цели, все `up == 1`):

- `redis-primary` :9121, `redis-replica` :9122 — redis_exporter
  (память, клиенты, команды, keyspace hits/misses, вытеснения, репликация);
- `redis-sentinel` :9123 — кворум, число живых сентинелов/реплик,
  epoch конфигурации, время ответа master'а на PING;
- `app` :8000 — HTTP-трафик и задержки (instrumentator), статусы кэша
  `cache_lookups_total{result}`, время доступа `cache_lookup_seconds`,
  `db_query_seconds`.

**Дашборд** «Лаба 3 — Redis и сервис кэширования»
([`dashboards/redis-lab3.json`](dashboards/redis-lab3.json), uid
`redis-lab3`, 20 панелей, provisioning — файл лежит в
`/var/lib/grafana/dashboards`; экспорт после прогона —
[evidence/grafana-dashboard.json](evidence/grafana-dashboard.json)):

- *Статус:* инстансы Redis в сети, кворум Sentinel, cache hit ratio (5 м),
  ошибки HTTP 5xx;
- *Приложение:* RPS по кодам, задержка p50/p95/p99, попадания/промахи/
  ошибки кэша, время доступа Redis vs PostgreSQL (p95), ошибки записи
  в кэш и 5xx;
- *Redis:* память и maxmemory, команды/с, клиенты, число ключей,
  hit ratio на уровне `INFO keyspace`, вытеснения и истечения TTL,
  реплика (слейвы, отставание), `redis_up` по инстансам;
- *Sentinel:* участники группы, epoch (ступенька = failover), время
  последнего успешного PING.

**Скриншоты дашборда** (сняты на живом стенде после нагрузочного
теста и failover; шкала времени — 6 ч, окно failover ~11:52 видно
на панелях «Статус инстансов», «Epoch конфигурации» и «Ошибки
сервиса» — рост записей в кэш с ошибкой без единого HTTP 5xx).
Три секции дашборда (20 панелей, одна прокрутка сверху вниз):

| Секция | Скриншот |
|--------|----------|
| Статус, RPS, задержки, попадания/промахи, время доступа к хранилищам | ![Дашборд, верх](evidence/dashboard.png) |
| Память, команды, клиенты, ключи, hit ratio INFO keyspace, вытеснения, репликация | ![Дашборд, середина](evidence/dashboard-part2.png) |
| Sentinel (участники, epoch, PING), `redis_up` по инстансам | ![Дашборд, низ](evidence/dashboard-part3.png) |

Панель «Ошибки HTTP 5xx (5 м)» показывает «нет данных» — это
корректно: HTTP 5xx за всё время наблюдения не было ни одного,
серия метрики не существует.

## Доказательства прогона

| Файл | Содержимое |
|------|------------|
| [evidence/stage-01-bootstrap.txt](evidence/stage-01-bootstrap.txt) | Лог подготовки хоста, версии |
| [evidence/stage-02-redis.txt](evidence/stage-02-redis.txt) | Топология: PONG, репликация, кворум, ACL, AOF+RDB, TTL |
| [evidence/stage-03-app.txt](evidence/stage-03-app.txt) | cache-aside, ACL `NOPERM`, 404, метрики |
| [evidence/stage-04-monitoring.txt](evidence/stage-04-monitoring.txt) | 4 цели Prometheus, дашборд в Grafana |
| [evidence/loadtest.txt](evidence/loadtest.txt) | Нагрузочный тест: три фазы, сводная таблица |
| [evidence/failover.txt](evidence/failover.txt) | Хронология отказа и восстановления |
| [evidence/grafana-dashboard.json](evidence/grafana-dashboard.json) | Экспорт дашборда из Grafana |
| [evidence/reboot-check.txt](evidence/reboot-check.txt) | Перезагрузка VM: 12 служб поднялись автоматически, эндпоинты отвечают |
| [evidence/dashboard.png](evidence/dashboard.png), [dashboard-part2.png](evidence/dashboard-part2.png), [dashboard-part3.png](evidence/dashboard-part3.png) | Скриншоты дашборда (сняты с работающего стенда через SSH-туннель) |
| [evidence/stage-05-loadtest.txt](evidence/stage-05-loadtest.txt), [evidence/stage-06-failover.txt](evidence/stage-06-failover.txt) | Полные логи этапов 5 и 6 |

## Находки при отладке

Полезные детали, которые пришлось разобрать по ходу (все проверены
на стенде):

1. **Синтаксис Sentinel-опций.** Все опции вида
   `sentinel down-after-milliseconds` требуют *имя наблюдаемого
   master'а*: `sentinel down-after-milliseconds mymaster 5000`. Без него
   `redis-server --sentinel` падает с `Unrecognized sentinel configuration
   statement` и юнит упирается в лимит перезапусков systemd
   (`systemctl reset-failed` перед повторным стартом).
2. **Репликация с отключённым default-пользователем.** При `user default
   off` на primary реплика обязана подключаться с учёткой — в конфиг
   нужны `masteruser labadmin` и `masterauth <пароль>`, иначе
   `master_link_status` остаётся `down`. Sentinel в этом же случае
   использует `sentinel auth-user` / `sentinel auth-pass`.
3. **PG_DSN с пробелами и `source`.** Файл окружения читает и systemd
   (`EnvironmentFile`), и скрипт через `source`: без кавычек bash разбивает
   `PG_DSN=host=... port=...` на несколько переменных и подключение падает
   с `fe_sendauth: no password supplied`.
4. **`sentinel.master_for()` на каждый запрос.** Так пул соединений
   пересоздавался на каждый вызов: под 20 потоками задержка выросла с
   ~1 мс до ~20 мс (хурма объектов и GC-паузы). Ленивое создание одного
   клиента на процесс вернуло штатные цифры; failover при этом
   сохраняется — `SentinelManagedConnection` переспрашивает адрес master'а
   при каждом (пере)подключении.
5. **`ThreadedConnectionPool(minconn=4)` стоил 30× производительности.**
   Пул psycopg2 держит в idle только до `minconn` соединений, остальные
   при возврате закрывает, а при нехватке создаёт заново (TCP + SCRAM)
   под одним замком класса. Замер: при `minconn=4` — ~650 пересозданий
   за 3 с и ~600 запросов/с; при `minconn=48` — ровно 48 подключений при
   старте и ~13 700 qps в микробенче, 4800+ rps сквозь приложение.
6. **Парсинг служебных ответов.** `INFO` — bulk-строка с CRLF
   (`tr -d '\r'` перед awk); у метрик с подписями значение — последнее
   поле строки (`$NF`), а не второе; имя сэмпла с подписью включает
   скобки: `cache_lookups_total{result="hit"}`.
7. **Grafana: файлы тарболла принадлежат uid из сборки.** `tar -xzf`
   распаковывает дистрибутив Grafana с владельцем uid 1000, а сервис
   работает от пользователя `grafana`. Фоновый обновлятор плагинов при
   каждом старте пытается заменить устаревшие плагины, падает с
   `permission denied` и оставляет плагины источников данных
   незарегистрированными: `/api/ds/query` отвечает 404
   `plugin.notRegistered`, и **все панели** показывают «нет данных», хотя
   Prometheus исправно отдаёт метрики. Лечится `chown -R grafana:grafana
   /opt/grafana-<версия>` в `04_monitoring.sh`; регрессия закрыта
   проверкой в `verify` (плагин `prometheus` в `/api/plugins` + живой
   запрос через `/api/ds/query`).

## Ограничения

- Все компоненты на одной VM (учебный стенд): порты и адреса заданы
  конфигурацией, отказ узла эмулируется остановкой сервиса, а не
  отдельной машиной.
- Failback (`SENTINEL FAILOVER`) возвращает исходную топологию,
  теряя асинхронно недореплицированные записи — для кэша это
  допустимо и описано выше; для хранилища сессий потребовала бы
  быстрая синхронная репликация или `WAIT`.

## Эксплуатация

- Автозапуск проверен перезагрузкой VM: все 12 служб (PostgreSQL,
  primary/replica, 3 Sentinel, приложение, 3 экспортёра, Prometheus,
  Grafana) поднялись через systemd без участия оператора,
  `healthz` → `ok/ok`, Sentinel видит master — см.
  [evidence/reboot-check.txt](evidence/reboot-check.txt).
- Доступ к веб-интерфейсам с хоста: IP VM напрямую недоступен,
  поэтому туннель через SSH OrbStack, например
  `ssh -N -L 13000:127.0.0.1:3000 root@redis-lab3@orb`
  и `http://127.0.0.1:13000` (Grafana), аналогично `9090` — Prometheus.
