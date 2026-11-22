# Лабораторная работа №1. Эксплуатация MongoDB

Развёртывание MongoDB на VM без Docker, управление ролевой моделью, резервное
копирование/восстановление и мониторинг с дашбордом.

Стенд: Ubuntu 24.04 (arm64, OrbStack VM), **MongoDB 8.0.34**,
**Percona mongodb_exporter 0.53.0**, **Prometheus 3.15.0**, **Grafana 13.2.4**.

## Содержание

- [Чек-лист требований](#чек-лист-требований)
- [Архитектура](#архитектура)
- [Быстрый старт](#быстрый-старт)
- [Часть 1. Базовая настройка](#часть-1-базовая-настройка)
- [Часть 2. Ролевая модель](#часть-2-ролевая-модель)
- [Часть 3. Бэкапы и восстановление](#часть-3-бэкапы-и-восстановление)
- [Часть 4. Мониторинг](#часть-4-мониторинг)
- [Ограничения и безопасность](#ограничения-и-безопасность)
- [Очистка стенда](#очистка-стенда)

## Чек-лист требований

| Требование | Реализация | Доказательство |
|---|---|---|
| Часть 1.1. Подготовка хоста и развёртывание MongoDB | [`scripts/01_bootstrap.sh`](scripts/01_bootstrap.sh): официальный apt-репозиторий MongoDB 8.0, пакеты `mongodb-org`, `mongosh`, `mongodb-database-tools`, конфиг `/etc/mongod.conf` | [01_bootstrap.log](evidence/01_bootstrap.log) |
| Часть 1.2. Автозапуск после перезагрузки | `systemctl enable mongod`; холодный старт VM проверен | [05_cold_start.log](evidence/05_cold_start.log) |
| Часть 1.3. Запуск / остановка / перезапуск | [`scripts/02_service.sh`](scripts/02_service.sh) `start\|stop\|restart` | [02_service.log](evidence/02_service.log) |
| Часть 1.4. Проверка доступности | `status` и `ping`: `systemctl is-active/is-enabled`, `mongod --version`, `db.runCommand({ping:1})`, `serverStatus` | [02_service.log](evidence/02_service.log) |
| Часть 2.1. Пользователи учебных баз | 6 рабочих пользователей + временный, см. таблицу ниже | [03_rbac.log](evidence/03_rbac.log) |
| Часть 2.2. Собственные роли | `orders_only`, `shop_support`, `logs_writer`, `metrics_reader`, временная `temp_read_all` | [03_rbac.log](evidence/03_rbac.log) |
| Часть 2.3. Назначение и отзыв ролей | `grantRolesToUser` / `revokeRolesFromUser` для `orders_only` | [03_rbac.log](evidence/03_rbac.log) |
| Часть 2.4. Изменение набора операций роли | `updateRole`: в `shop_support` добавлен `insert` на `study_shop.tickets` | [03_rbac.log](evidence/03_rbac.log) |
| Часть 2.5. Доступ только к коллекции | `orders_reader` → `orders_only` (`find` только на `study_shop.orders`) | [03_rbac.log](evidence/03_rbac.log) |
| Часть 2.6. Удаление роли и пользователя | Удалены `temp_analyst` и `temp_read_all`, проверено `getUser`/`getRole` | [03_rbac.log](evidence/03_rbac.log) |
| Часть 3.1. Бэкап одной базы | `mongodump --db study_shop --gzip --archive` | [04_backup_restore.log](evidence/04_backup_restore.log) |
| Часть 3.2. Бэкап всех баз | `mongodump --gzip --archive` | [04_backup_restore.log](evidence/04_backup_restore.log) |
| Часть 3.3. Несколько копий без перезаписи | Каталог на копию + UTC-метка + суффикс при совпадении секунды; ротация `BACKUP_RETENTION=5` | [04_backup_restore.log](evidence/04_backup_restore.log) |
| Часть 3.4. Восстановление после удаления коллекции | `orders` удалена → `mongorestore --nsInclude` → 500 документов и 3 индекса | [04_backup_restore.log](evidence/04_backup_restore.log) |
| Часть 4.1. Экспортёр метрик | Percona `mongodb_exporter` как systemd-сервис, отдельный пользователь `exporter` с ролью `metrics_reader` | [06_monitoring.log](evidence/06_monitoring.log) |
| Часть 4.2. Полезные метрики | 15 панелей: операции, документы, соединения, сеть, память, кэш, блокировки, команды | [06_monitoring_checks.log](evidence/06_monitoring_checks.log) |
| Часть 4.3. Дашборд | Grafana provisioning: datasource + JSON-дашборд | Скриншот ниже |
| Часть 4.4. Нагрузка и её влияние | 4 воркера × 180 с, 798 454 операции, пик 6 966 ops/s | [07_loadtest.log](evidence/07_loadtest.log) |

## Архитектура

```mermaid
flowchart LR
  ops[Скрипты<br/>mongosh / mongodump] -->|27017, localhost| mongo[(MongoDB 8.0<br/>study_shop, study_logs)]
  exporter[mongodb_exporter<br/>:9216] -->|clusterMonitor| mongo
  prometheus[Prometheus<br/>:9090, scrape 5s] --> exporter
  grafana[Grafana<br/>:3000] --> prometheus
```

- Сам MongoDB слушает только `127.0.0.1:27017`; наружу открыты порты сервисов мониторинга: 3000 (Grafana), 9090 (Prometheus), 9216 (экспортёр).
- Prometheus, Grafana и экспортёр установлены нативно (без Docker) и включены в автозапуск.
- Все параметры стенда — в `.env` (шаблон: [`.env.example`](.env.example)), сам `.env` в git не попадает.

## Быстрый старт

На чистой Ubuntu 22.04/24.04 (amd64 или arm64):

```bash
cd lab1-mongodb
cp .env.example .env          # при необходимости поменяйте пароли
sudo ./scripts/run_all.sh
```

Скрипт последовательно развернёт MongoDB, создаст роли и пользователей, снимет
бэкапы, восстановит коллекцию, поднимет мониторинг и прогонит нагрузку.

Отдельные шаги:

```bash
sudo ./scripts/01_bootstrap.sh          # установка и первичная настройка
sudo ./scripts/02_service.sh status     # start|stop|restart|status|ping
sudo ./scripts/03_roles_users.sh        # RBAC + проверка реальных прав
sudo ./scripts/04_backup.sh one|all|list
sudo ./scripts/05_restore.sh [archive]  # по умолчанию свежий one-архив
sudo ./scripts/06_monitoring.sh         # exporter + Prometheus + Grafana
LOAD_SECONDS=120 LOAD_WORKERS=4 sudo ./scripts/07_loadtest.sh
```

После установки:

- Grafana — `http://<host>:3000` (admin / пароль из `GRAFANA_ADMIN_PASSWORD`, по умолчанию `LabGrafana2026`; анонимный просмотр включён);
- Prometheus — `http://<host>:9090`;
- метрики экспортёра — `http://<host>:9216/metrics`.

Если VM не доступна напрямую с рабочей машины, порты можно пробросить:

```bash
ssh -N -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 user@<host>
```

## Часть 1. Базовая настройка

[`01_bootstrap.sh`](scripts/01_bootstrap.sh) выполняет:

1. ставит `ca-certificates`, `curl`, `gnupg`, `jq`;
2. добавляет официальный репозиторий MongoDB 8.0 с ключом и архитектурой `dpkg --print-architecture`;
3. устанавливает `mongodb-org`, `mongodb-mongosh`, `mongodb-database-tools`;
4. пишет `/etc/mongod.conf`: `dbPath=/var/lib/mongodb`, лог `/var/log/mongodb/mongod.log`, `bindIp: 127.0.0.1`;
5. создаёт администратора и учебные базы (`mongosh/seed.js`);
6. включает авторизацию и `systemctl enable mongod`.

> На чистом хосте авторизация на несколько секунд отключается, чтобы создать
> первого пользователя через localhost exception. Повторный запуск скрипта
> видит `authorization: enabled` и не трогает рабочую конфигурацию.

Учебные данные: `study_shop.products` (120), `study_shop.orders` (500),
`study_shop.tickets` (40), `study_logs.events` (300), индексы по SKU, статусам и времени.

Управление сервисом и проверка доступности:

```text
systemd:   active=active enabled=enabled
version:   db version v8.0.34
ping:      {"ok":1}
```

Автозапуск проверен холодным стартом VM (`orb stop` / `orb start`): через 20 секунд
все четыре сервиса (`mongod`, `mongodb-exporter`, `prometheus`, `grafana`) активны,
`mongod` отвечает `ok: 1`, данные на месте (500 заказов). Лог:
[05_cold_start.log](evidence/05_cold_start.log).

## Часть 2. Ролевая модель

Роли и пользователи создаются идемпотентно в [`mongosh/roles.js`](mongosh/roles.js),
затем [`03_roles_users.sh`](scripts/03_roles_users.sh) проверяет права реальными
подключениями от имени каждого пользователя.

| Пользователь | Роль | Права |
|---|---|---|
| `shop_reader` | `read@study_shop` | чтение всей учебной БД магазина |
| `shop_writer` | `readWrite@study_shop` | чтение и запись в `study_shop` |
| `support_agent` | `shop_support@admin` | `find/update/insert` на `tickets`, `find` на `orders`; удалять коллекции нельзя |
| `orders_reader` | `orders_only@admin` | **только** `find` на `study_shop.orders` |
| `log_ingest` | `logs_writer@admin` | **только** `insert` в `study_logs.events`, читать нельзя |
| `exporter` | `metrics_reader@admin` | наследует `clusterMonitor` для снятия метрик |
| `temp_analyst` | `temp_read_all@admin` | создан и удалён в рамках демонстрации |

Что показано в логе:

- создание собственных ролей с точными `resource/actions`;
- выдача `orders_only` пользователю `shop_reader` и отзыв обратно;
- `updateRole` для `shop_support`: добавлено действие `insert` на `tickets`
  (видно состояние до и после);
- коллекционный доступ: `orders_reader` читает `orders`, но получает `DENIED`
  на `products`;
- `log_ingest` пишет события, но не может их прочитать;
- удаление временного пользователя и роли с проверкой `exists: false`.

Проверки печатают `ALLOWED`/`DENIED` и падают с ошибкой, если фактическое право
не совпало с ожидаемым. Полный вывод: [03_rbac.log](evidence/03_rbac.log).

## Часть 3. Бэкапы и восстановление

[`04_backup.sh`](scripts/04_backup.sh):

- `one` — `mongodump --db study_shop --gzip --archive=<dir>/one.archive.gz`;
- `all` — дамп всех баз в `all.archive.gz`;
- каждая копия лежит в `backups/<UTC-время>-<mode>[-N]/`; суффикс `-N`
  исключает перезапись двух копий, созданных в одну секунду;
- в `manifest.txt` пишутся размер, SHA-256 и список коллекций;
- хранится последние `BACKUP_RETENTION=5` каталогов, более старые удаляются.

Проверка ротации: создано 8 копий, осталось 5, имена уникальны.

[`05_restore.sh`](scripts/05_restore.sh) берёт самый свежий `one.archive.gz`,
удаляет `study_shop.orders`, восстанавливает только её через
`mongorestore --nsInclude='study_shop.orders' --drop` и проверяет результат:

```text
orders до удаления: 500
orders после удаления: 0
finished restoring study_shop.orders (500 documents, 0 failures)
orders после восстановления: 500
  _id_: {"_id":1}
  order_no_1: {"order_no":1}
  status_1_created_at_-1: {"status":1,"created_at":-1}
```

Лог: [04_backup_restore.log](evidence/04_backup_restore.log).

## Часть 4. Мониторинг

### Экспортёр и сбор метрик

- **Percona mongodb_exporter 0.53.0** — готовый экспортёр, умеет `serverStatus`,
  `collStats`, `dbStats`, `currentOp`; запускается systemd-юнитом
  `mongodb-exporter.service` с `--collect-all`.
- Отдельный пользователь `exporter` с кастомной ролью `metrics_reader`,
  которая наследует только `clusterMonitor`.
- **Prometheus 3.15.0** скрапит `127.0.0.1:9216` каждые 5 секунд, хранит данные 15 дней.
- **Grafana 13.2.4** получает datasource и дашборд через provisioning,
  поэтому дашборд воспроизводится на чистой машине.

### Выбранные метрики

| Панель | Метрика | Зачем нужна |
|---|---|---|
| Операции по типам | `rate(mongodb_ss_opcounters[1m])` | профиль нагрузки: чтение/запись/команды |
| Документы по операциям | `rate(mongodb_ss_metrics_document[1m])` | реальный объём обработанных документов |
| Соединения | `mongodb_ss_connections` | утечки соединений и приближение к лимиту |
| Сетевой трафик | `rate(mongodb_ss_network_bytesIn/Out[1m])` | крупные ответы, неэффективные выборки |
| Память | `mongodb_ss_mem_resident/virtual` | рост памяти и давление на хост |
| Кэш WiredTiger | `mongodb_ss_wt_cache_*` | заполнение кэша и грязные страницы |
| Документы в коллекциях | `mongodb_collstats_storageStats_count` | рост данных, проверка восстановления |
| Скорость ключевых команд | `rate(metrics.commands.*_total[5m])` | какие команды создают нагрузку |
| Очередь глобальной блокировки | `mongodb_ss_globalLock_currentQueue` | конкуренция за блокировки |

### Нагрузка и результат

[`07_loadtest.sh`](scripts/07_loadtest.sh) запускает 4 параллельных `mongosh`-воркера
([`mongosh/load.js`](mongosh/load.js)): вставка заказов, выборка по SKU, обновление,
агрегация каждые 10 итераций и запись событий в `study_logs`. Документы помечены
`synthetic: true` и удаляются после теста.

За 180 секунд:

| Показатель | Значение |
|---|---|
| Всего операций | 798 454 |
| Средняя скорость | 4 435.86 ops/s |
| Пик по Prometheus | 6 965.75 ops/s |
| Пик вставок документов | 3 391.2 docs/s |
| Пик соединений | 23 |
| Пик сетевого входящего трафика | 1.59 MB/s |
| Пик заполнения кэша WiredTiger | 4.65 % |

Пиковые значения получены запросами `max_over_time(...[40m:5s])`, полный вывод:
[07_prometheus_load_summary.txt](evidence/07_prometheus_load_summary.txt).

![Дашборд Grafana: всплеск нагрузки и возврат к baseline](docs/img/grafana-dashboard-load.png)

На графике видны рост `insert`/`command`, всплеск вставок и чтений документов,
рост соединений и сети, а также возврат к исходному уровню после остановки
генераторов. Дополнительный скриншот с окном 2 часа (до/во время/после):
[docs/img/grafana-dashboard-2h.png](docs/img/grafana-dashboard-2h.png).

Проверка после холодного старта: все сервисы `active/enabled`, цель Prometheus
`up=1`, Grafana `database: ok`, дашборд содержит 15 панелей —
[06_monitoring_checks.log](evidence/06_monitoring_checks.log).

## Ограничения и безопасность

- Стенд учебный, не production: один узел, без replica set и шардирования,
  без TLS (в задании не требуется), Grafana с анонимным просмотром.
- MongoDB слушает только loopback; мониторинг открыт на VM-портах 3000/9090/9216.
- Пароли по умолчанию лежат в `.env.example` только для воспроизводимости;
  реальный `.env` исключён из git. Для публичного стенда пароли нужно заменить.
- `01_bootstrap.sh` использует короткое окно без авторизации для создания первого
  администратора — стандартный приём localhost exception, но не для production.
- Prometheus хранит 15 дней метрик; при пересоздании VM история теряется.

## Очистка стенда

```bash
orb stop mongo-lab1 && orb delete mongo-lab1   # если стенд в OrbStack
```

На обычной VM:

```bash
sudo systemctl disable --now mongod mongodb-exporter prometheus grafana
sudo apt-get purge -y mongodb-org mongodb-org-* mongodb-mongosh mongodb-database-tools
sudo rm -rf /var/lib/mongodb /var/log/mongodb /var/lib/prometheus /var/lib/grafana
```

## Повторная проверка готовности — 6 ноября 2026

После запуска VM подтверждены `active` у MongoDB, экспортёра, Prometheus
и Grafana. Повторены проверки реальных разрешений пользователей, бэкап
одной и всех баз, удаление и восстановление учебной коллекции. Восстановлены
500 заказов и индексы, ошибок восстановления нет. Сохранён новый лог:
[readiness-check.txt](evidence/readiness-check.txt). Остальные доказательства
мониторинга, нагрузки и холодного старта приведены в соответствующих разделах.
