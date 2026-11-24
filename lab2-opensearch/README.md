# Лабораторная работа №2. Эксплуатация OpenSearch 3.8

Трёхузловой кластер OpenSearch с разделением hot/warm, собственной PKI,
ролевой моделью, сбором логов nginx через Fluent Bit в data stream,
управлением жизненным циклом индексов (ISM) и мониторингом Prometheus + Grafana.

Стенд: Ubuntu 24.04 (arm64, OrbStack VM), **OpenSearch 3.8.0**,
**OpenSearch Dashboards 3.8.0**, **fluent-bit 5.1.4**, **prometheus-exporter 3.8.0.0**,
**Prometheus 3.15.0**, **Grafana 13.2.4**, **nginx 1.24**.

## Содержание

- [Чек-лист требований](#чек-лист-требований)
- [Архитектура](#архитектура)
- [Быстрый старт](#быстрый-старт)
- [Часть 1. Кластер и TLS](#часть-1-кластер-и-tls)
- [Часть 2. Ролевая модель](#часть-2-ролевая-модель)
- [Часть 3. Логи nginx, Fluent Bit и ISM](#часть-3-логи-nginx-fluent-bit-и-ism)
- [Часть 4. Мониторинг](#часть-4-мониторинг)
- [Часть 5. Dashboards и эксплуатация](#часть-5-dashboards-и-эксплуатация)
- [Грабли OpenSearch 3.8](#грабли-opensearch-38)
- [Ограничения и безопасность](#ограничения-и-безопасность)
- [Очистка стенда](#очистка-стенда)

## Чек-лист требований

| Требование | Реализация | Доказательство |
|---|---|---|
| 1.1. Развёртывание кластера из 3 узлов без Docker | [`scripts/01_bootstrap.sh`](scripts/01_bootstrap.sh), [`scripts/03_cluster.sh`](scripts/03_cluster.sh): три systemd-юнита `opensearch@nodeN` на одном хосте, порты 9200/9201/9202 и 9300/9301/9302 | [cluster.txt](evidence/cluster.txt) |
| 1.2. Разделение hot/warm | `node.attr.temp` (`hot` у node1/node2, `warm` у node3) + действие `allocation` в ISM; ролей `data_hot`/`data_warm` в 3.x нет | [cluster.txt](evidence/cluster.txt) |
| 1.3. TLS на REST и транспорте | Собственный CA, отдельные сертификаты узлов и admin (`scripts/02_certs.sh`), `plugins.security.ssl.*` в `opensearch.yml` | [cluster.txt](evidence/cluster.txt) |
| 2.1. Пользователи и роли | 5 ролей (`logs_writer`, `logs_reader`, `metrics_reader`, `dashboards_user`, `lab_admin`) и 5 пользователей, [`scripts/04_roles_users.sh`](scripts/04_roles_users.sh) | [rbac.txt](evidence/rbac.txt) |
| 2.2. Проверка фактических прав | 14 запросов к API от имени каждого пользователя: запись/чтение логов, метрики, Security API, аудит | [rbac.txt](evidence/rbac.txt) |
| 3.1. JSON-логи nginx | `log_format json` в [`nginx/json-log.conf`](nginx/json-log.conf), страница в [`nginx/lab2.conf`](nginx/lab2.conf), [`scripts/06_nginx.sh`](scripts/06_nginx.sh) | [logs-ingest.txt](evidence/logs-ingest.txt) |
| 3.2. Перекладчик Fluent Bit | tail → `opensearch` output, TLS + basic auth, `Suppress_Type_Name On`, [`scripts/07_fluentbit.sh`](scripts/07_fluentbit.sh) | [logs-ingest.txt](evidence/logs-ingest.txt) |
| 3.3. Шаблон индекса и data stream | `nginx-logs-template` с явными маппингами и `data_stream: {}`, data stream `logs` ([`scripts/08_index_mgmt.sh`](scripts/08_index_mgmt.sh)) | [lifecycle-run.txt](evidence/lifecycle-run.txt) |
| 3.4. Политика хранения (ISM) | `logs-ism`: hot → rollover (1 МБ / 1 мин) → warm (аллокация на `temp=warm`) → delete (10 мин) | [lifecycle-run.txt](evidence/lifecycle-run.txt) |
| 4.1. Экспортёр метрик | Плагин `prometheus-exporter`, эндпоинт `/_prometheus/metrics`, отдельный пользователь `metrics_reader` | [monitoring.txt](evidence/monitoring.txt) |
| 4.2. Prometheus | Scrape трёх узлов по HTTPS с basic auth и проверкой CA, 3 живые цели | [monitoring.txt](evidence/monitoring.txt) |
| 4.3. Дашборд Grafana | 8 панелей: статус кластера, узлы, шарды, heap, CPU, диск ([`monitoring/grafana/dashboards/opensearch-lab2.json`](monitoring/grafana/dashboards/opensearch-lab2.json)) | [monitoring.txt](evidence/monitoring.txt), [grafana-dashboard.json](evidence/grafana-dashboard.json) |
| 5.1. OpenSearch Dashboards за TLS | nginx терминирует TLS на 5601, Dashboards слушает 5610 по HTTP, авторизация в кластере | [dashboards.txt](evidence/dashboards.txt) |
| 5.2. Импорт saved objects | data view `logs*`, saved search и дашборд через `_import` ([`dashboard_templates/lab2-dashboard.ndjson`](dashboard_templates/lab2-dashboard.ndjson)) | [dashboards.txt](evidence/dashboards.txt) |
| 5.3. Наблюдение за жизненным циклом | 6000 запросов, ротация, переезд backing-индекса на warm-узел, удаление по возрасту ([`scripts/10_traffic.sh`](scripts/10_traffic.sh)) | [lifecycle-run.txt](evidence/lifecycle-run.txt) |

## Архитектура

```mermaid
flowchart LR
  browser[Браузер] -->|5601 TLS| nginxD[nginx<br/>Dashboards proxy]
  nginxD -->|5610 HTTP| dash[OpenSearch Dashboards]
  dash -->|9200 HTTPS| cluster

  nginxW[nginx :80<br/>JSON access log] -->|tail| fb[Fluent Bit]
  fb -->|9200 HTTPS<br/>log_writer| cluster

  subgraph cluster[Кластер lab2-opensearch]
    n1[node1 :9200/:9300<br/>cluster_manager + data<br/>temp=hot]
    n2[node2 :9201/:9301<br/>data<br/>temp=hot]
    n3[node3 :9202/:9302<br/>data<br/>temp=warm]
  end

  prom[Prometheus :9090] -->|9200-9202 HTTPS<br/>metrics_reader| cluster
  graf[Grafana :3000] --> prom
```

- Все узлы — отдельные процессы на одной VM, TLS на транспорте и REST, security-плагин включён.
- `node1` — единственный `cluster_manager`, данные есть на всех трёх узлах.
- Наружу открыты 80 (nginx), 3000 (Grafana), 5601 (Dashboards через TLS), 9090 (Prometheus); порты OpenSearch слушают `127.0.0.1`.
- Параметры стенда и пароли — в `.env` (шаблон [`.env.example`](.env.example)); `.env` не попадает в git.

## Быстрый старт

На чистой Ubuntu 22.04/24.04:

```bash
cd lab2-opensearch
cp .env.example .env        # при необходимости поменяйте пароли
sudo ./scripts/run_all.sh
```

Полный прогон занимает ~6–8 минут: подготовка хоста, TLS, кластер, RBAC, nginx,
шаблон и data stream, Fluent Bit, Dashboards, мониторинг, трафик.

Отдельные этапы:

```bash
sudo ./scripts/01_bootstrap.sh          # пакеты, OpenSearch, Dashboards, Prometheus, Grafana, Fluent Bit
sudo ./scripts/02_certs.sh              # CA, сертификаты узлов и admin, хеши пользователей
sudo ./scripts/03_cluster.sh            # 3 узла, hot/hot/warm
sudo ./scripts/04_roles_users.sh        # роли, пользователи, проверка прав
sudo ./scripts/06_nginx.sh              # страница и JSON-логи
sudo ./scripts/08_index_mgmt.sh         # шаблон, data stream, ISM-политика
sudo ./scripts/07_fluentbit.sh          # доставка логов
sudo ./scripts/05_dashboards.sh         # Dashboards + импорт saved objects
sudo ./scripts/09_monitoring.sh         # экспортёр, Prometheus, Grafana
sudo ./scripts/10_traffic.sh 6000 300   # трафик и наблюдение за ISM
WAIT_DELETE=1 sudo ./scripts/10_traffic.sh 6000 700   # дождаться удаления индексов
```

После прогона:

- OpenSearch REST — `https://<host>:9200` (порт привязан к localhost; для внешнего доступа используйте проброс `ssh -L`);
- Dashboards — `https://<host>:5601`, вход `admin` / пароль из `.env`;
- Grafana — `http://<host>:3000` (admin / `GRAFANA_ADMIN_PASSWORD`, анонимный просмотр включён);
- Prometheus — `http://<host>:9090`.

## Часть 1. Кластер и TLS

### 1.1. Раскладка узлов

| Узел | HTTP / transport | Роли | `node.attr.temp` | Назначение |
|---|---|---|---|---|
| node1 | 9200 / 9300 | `cluster_manager,data,ingest` | `hot` | менеджер кластера + горячие данные |
| node2 | 9201 / 9301 | `data,ingest` | `hot` | горячие данные |
| node3 | 9202 / 9302 | `data,ingest` | `warm` | тёплые данные, переезд по ISM |

Каждый узел — отдельный `systemd`-юнит `opensearch@nodeN` с собственным
`OPENSEARCH_PATH_CONF=/etc/opensearch/nodeN`, своим каталогом данных и своими
сертификатами:

```bash
systemctl status opensearch@node1
curl --cacert /etc/opensearch/certs/root-ca.pem -u admin:... https://127.0.0.1:9200/_cluster/health
curl --cacert /etc/opensearch/certs/root-ca.pem -u admin:... "https://127.0.0.1:9200/_cat/nodeattrs?v&h=node,attr,value"
```

Почему не `data_hot`/`data_warm`: в OpenSearch 3.x (как и в 2.x) таких ролей
узлов **нет** — они были в OpenSearch 1.x/Elasticsearch 7. Если прописать
`node.roles: [data_hot]`, узел не стартует. Разделение уровней делается
атрибутом `node.attr.temp` и настройкой аллокации (`index.routing.allocation.require.temp`),
которую выставляет ISM-действие `allocation`.

### 1.2. TLS

Скрипт [`scripts/02_certs.sh`](scripts/02_certs.sh) создаёт собственный CA
(730 дней, `basicConstraints=critical,CA:TRUE`) и подписывает им:

- `admin.pem` — DN `CN=admin`, для `securityadmin` и REST-аутентификации;
- `node1..3.pem` — DN `CN=nodeN`, SAN `DNS:localhost,DNS:nodeN,IP:127.0.0.1,IP:<host>`,
  для транспорта и REST.

Ключи генерируются сразу в PKCS#8 (`openssl pkcs8 -topk8 -nocrypt`), иначе
OpenSearch отказывается их читать. `plugins.security.nodes_dn` перечисляет DN
всех трёх узлов: транспорт принимает только сертификаты кластера.
Проверка имени хоста на транспорте отключена, потому что узлы соединяются по
`127.0.0.1`, а SAN содержит IP.

Пароли пользователей хешируются (`htpasswd -bnBC 10`) и записываются в
`internal_users.yml` — security-индекс инициализируется из этого файла при
первом старте. Повторный запуск скрипта применяет файл через
`securityadmin.sh -f internal_users.yml`: полное применение (`-cd`) перезаписало
бы роли и сопоставления файлами из дистрибутива, а `-f` меняет только список
пользователей.

## Часть 2. Ролевая модель

Пользователи и роли (пароли — в `.env`):

| Пользователь | Роль | Что может | Что не может |
|---|---|---|---|
| `log_writer` | `logs_writer` | индексация и bulk только в data stream `logs` | читать логи, Security API, аудит |
| `log_reader` | `logs_reader` | `read` на `logs*` | писать, создавать индексы |
| `metrics_reader` | `metrics_reader` | явный список действий health/state/stats/nodes info/nodes stats/Prometheus и `indices:monitor/stats` | читать логи, писать |
| `dash_user` | `dashboards_user` | `read` на `logs*`, вход в Dashboards | `_cat/indices`, Security API |
| `lab_operator` | `lab_admin` | всё (`*`) + Security REST API | — |
| `admin` | `all_access` (резервная) | всё | — |

Скрипт не просто создаёт объекты, но и проверяет права реальными запросами
(14 проверок, см. [evidence/rbac.txt](evidence/rbac.txt)).

Тонкости Security API OpenSearch 3.8, на которых легко споткнуться:

1. **PUT, а не POST.** `POST /_plugins/_security/api/roles/<name>` возвращает
   `405 Method Not Allowed`. Создание и обновление — `PUT`.
2. **Сопоставление роли** задаётся `PUT /_plugins/_security/api/rolesmapping/<role>`
   с полным телом `{backend_roles, hosts, users, and_backend_roles}`. `PATCH`
   с частичным телом отвечает `400 Wrong request body`.
3. **Запись ограничена точным именем data stream `logs`.** Кластерное действие
   `indices:data/write/bulk`, индексные `bulk*`, `index*` и `mapping/put`
   разрешают доставку JSON-логов и обновление маппинга. Прав создавать индексы нет.
   Отдельно проверяются отказы на запись/создание `logs-check`, чтение `logs`
   и доступ к Security API. Не используется широкая группа `cluster_composite_ops`.
4. **Политика паролей** (`plugins.security.restapi.password_validation_regex`)
   требует ≥ 8 символов, заглавную и строчную буквы, цифру и спецсимвол, а также
   запрещает пароль, содержащий имя пользователя. Поэтому в `.env` пароли вида
   `Wr1ter_Lab_2026`: подчёркивание безопасно в URL, base64, YAML и shell.
5. **Security REST API — двухуровневый доступ.** Роль должна быть в
   `plugins.security.restapi.roles_enabled` (см. `opensearch.yml`) **и** иметь
   соответствующее действие. Поэтому `lab_admin` добавлен в этот список.
6. **Резервного `admin` нельзя изменить через API** (`403 Resource 'admin' is reserved`) —
   пароль меняется хешем в `internal_users.yml` + `securityadmin.sh`.

## Часть 3. Логи nginx, Fluent Bit и ISM

### 3.1. nginx

[`nginx/json-log.conf`](nginx/json-log.conf) определяет формат `json`
(`@timestamp`, `remote_addr`, `method`, `uri`, `status`, `request_time`,
`request_id`), [`nginx/lab2.conf`](nginx/lab2.conf) — статическую страницу на
порту 80 с `access_log /var/log/nginx/access.json json`.

### 3.2. Fluent Bit

```ini
[INPUT]
    Name    tail
    Path    /var/log/nginx/access.json
    Parser  json

[OUTPUT]
    Name                opensearch
    Host                127.0.0.1
    Port                9200
    TLS                 On
    TLS.CA_File         /etc/opensearch/node1/root-ca.pem
    HTTP_User           log_writer
    HTTP_Passwd         ...
    Index               logs
    Suppress_Type_Name  On
```

`Suppress_Type_Name On` обязателен: Fluent Bit по умолчанию добавляет `_type`
в метаданные bulk-запроса, а OpenSearch 3.x типы удалил и отвечает
`400 Action/metadata line [1] contains an unknown parameter [_type]`.
Проверка: скрипт делает контрольный bulk от имени `log_writer` и сравнивает
число документов в data stream.

### 3.3. Шаблон и data stream

`nginx-logs-template` (`index_patterns: ["logs"]`, `data_stream: {}`) задаёт
явные маппинги: `@timestamp` (date), `remote_addr` (ip), `status` (integer),
`request_time` (float), остальные строки — `keyword`/`text`.
Аллокация по умолчанию — `index.routing.allocation.require.temp: hot`.

### 3.4. ISM-политика

```json
hot    → actions: allocation(temp=hot), rollover(min_primary_shard_size=1mb, min_index_age=1m)
       → transition: min_index_age=1m → warm
warm   → actions: allocation(temp=warm)
       → transition: min_index_age=10m → delete
delete → actions: delete
```

Что важно понимать:

- ISM сначала **выполняет действия текущего состояния**, и только потом
  проверяет условия перехода. Поэтому аллокация задаётся действием в каждом
  состоянии, а не только настройкой индекса.
- Ротация data stream выполняется ISM корректно: счётчик `generation`
  увеличивается, новый backing-индекс становится write-индексом, а старый
  переезжает на `temp=warm` и затем удаляется.
- **Настройка `index.plugins.index_state_management.rollover_skip: true` ломает
  жизненный цикл.** Она пропускает rollover и у write-индекса, после чего ISM
  помечает индекс как «уже прокрученный», переводит его в warm и не может
  удалить: `index [...] is the write index for data stream [logs] and cannot be deleted`.
  В шаблоне этой настройки нет намеренно.
- Интервал планировщика ISM задан в `opensearch.yml`:
  `plugins.index_state_management.job_interval: 1` (минута). Без него
  по умолчанию 5 минут, и лабораторная «не успевает» за временем занятия.

Первоначальный прогон с 6000 запросов и ротацией по размеру сохранён в
[evidence/lifecycle-run.txt](evidence/lifecycle-run.txt) как исторический.
После исправления порогов выполнен новый полный цикл с малой нагрузкой:
создание 12:22:22 UTC → rollover 12:25:57 → warm 12:27:58 → удаление 12:34:01.
Наблюдение подтверждает работу временного условия независимо от достижения
1 МБ. Порог 1 минута проверяется задачей ISM, поэтому фактическая ротация
произошла позже; удаление также не имеет секундной точности.
Доказательство: [readiness-lifecycle.txt](evidence/readiness-lifecycle.txt).

## Часть 4. Мониторинг

- Плагин `prometheus-exporter 3.8.0.0` ставится через `opensearch-plugin` и требует
  перезапуска узлов; эндпоинт — `https://127.0.0.1:9200/_prometheus/metrics`.
- Пользователь `metrics_reader` получает только явные действия:
  `cluster:monitor/health`, `cluster:monitor/state`, `cluster:monitor/stats`,
  `cluster:monitor/nodes/info`, `cluster:monitor/nodes/stats`,
  `cluster:monitor/prometheus/metrics` и `indices:monitor/stats` на `*`.
  Без последнего экспортёр отвечает `500 no permissions for [indices:monitor/stats]`:
  плагин внутри собирает статистику индексов. Читать сами логи пользователь
  по-прежнему не может (`403`).
- Prometheus скрапит три узла по HTTPS с basic auth и `ca_file`, `server_name: localhost`.
- Grafana отдаёт дашборд через provisioning (datasource с `uid: prometheus`,
  8 панелей: статус кластера, число узлов, активные шарды, доля размещённых шардов,
  heap и CPU по узлам, свободное место, шарды по состояниям).

Проверки (см. [evidence/monitoring.txt](evidence/monitoring.txt)):
`metrics_reader` получает 200 на `/_prometheus/metrics` и 403 на запись в `logs`,
Prometheus видит `up == 1` для трёх целей, Grafana отдаёт дашборд по API.

## Часть 5. Dashboards и эксплуатация

Схема: `браузер → nginx:5601 (TLS) → Dashboards:5610 (HTTP) → node1:9200 (HTTPS)`.

- nginx использует сертификат **узла node1**: у него есть SAN `127.0.0.1`/`localhost`,
  поэтому клиент с `--cacert root-ca.pem` проходит проверку. Admin-сертификат для
  этого не годится — в нём только `CN=admin`.
- `/api/status` за плагином безопасности отвечает `401` без учётных данных,
  поэтому готовность проверяется от имени `admin`.
- Импорт сохранённых объектов требует заголовок `osd-xsrf: true`
  (`kbn-xsrf` уже недостаточно: `400 Request must contain the osd-xsrf header`).
- NDJSON содержит data view `logs*` (`@timestamp` как поле времени), saved search
  и дашборд «Лабораторная №2 — OpenSearch 3.8». В Dashboards 3.x тип saved object
  `markdown` не поддерживается — панель-текст убрана, описание стенда живёт в README.

## Грабли OpenSearch 3.8

Собраны здесь, потому что каждую пришлось ловить на стенде:

| Симптом | Причина | Решение |
|---|---|---|
| Узел не стартует: `unknown role [data_hot]` | в 3.x нет ролей `data_hot`/`data_warm` | `node.attr.temp` + ISM `allocation` |
| `400 contains an unknown parameter [_type]` | Fluent Bit добавляет `_type` в bulk | `Suppress_Type_Name On` |
| `403 no permissions for [indices:data/write/bulk]` при полных индексных правах | bulk проверяется и на кластерном уровне | добавить точное кластерное `indices:data/write/bulk` |
| `405` на `POST /_plugins/_security/api/roles/...` | API принимает только PUT | PUT с полным телом |
| `400 Wrong request body` на `PATCH rolesmapping` | PATCH требует полное тело | PUT с полным телом |
| `409 version_conflict_engine_exception` при повторном PUT ISM-политики | обновление требует `if_seq_no`/`if_primary_term` | читать `_seq_no`/`_primary_term` и передавать параметрами |
| Индекс не ротируется и не удаляется | `rollover_skip: true` в шаблоне | убрать настройку |
| `500 no permissions for [indices:monitor/stats]` у Prometheus | экспортёр читает статистику индексов | выдать `indices:monitor/stats` |
| `400 Request must contain the osd-xsrf header` | заголовок переименован | `osd-xsrf: true` |
| `curl` к 5601 падает с ошибкой сертификата | admin-сертификат без SAN | терминация сертификатом узла |

## Ограничения и безопасность

- Все три узла живут на одной VM: это учебная модель hot/warm, отказоустойчивости
  хоста нет. Транспорт слушает `127.0.0.1`, поэтому кластер нельзя расширить на
  другую машину без смены `network.host` и перевыпуска сертификатов с нужными SAN.
- Сертификаты самоподписанные (собственный CA): клиентам нужен `--cacert`.
- Пароли лежат в `.env` (не в git) и попадают в конфиги Prometheus, Fluent Bit и
  Dashboards с правами `0640 root:root`/`root:grafana`. Для продакшена нужны
  keystore/секрет-хранилище и ротация.
- ISM-интервал 1 минута и пороги 1 МБ / 1 / 10 минут выбраны для демонстрации за
  одно занятие; в продакшене ротация обычно измеряется днями и десятками ГБ.
- Dashboards работает под одним сервисным пользователем; многопользовательский
  вход через Security-плагин и tenants в лабораторной не настраивается.

## Очистка стенда

```bash
sudo systemctl disable --now opensearch@node1 opensearch@node2 opensearch@node3 \
  opensearch-dashboards fluent-bit prometheus grafana nginx
sudo rm -rf /opt/opensearch /opt/opensearch-dashboards /etc/opensearch \
  /var/lib/opensearch /var/log/opensearch /etc/fluent-bit /etc/prometheus \
  /etc/grafana /var/lib/grafana /opt/prometheus /opt/grafana
sudo rm -f /etc/systemd/system/opensearch@.service /etc/systemd/system/opensearch-dashboards.service \
  /etc/systemd/system/prometheus.service /etc/systemd/system/grafana.service
sudo userdel -r opensearch 2>/dev/null; sudo userdel -r prometheus 2>/dev/null; sudo userdel -r grafana 2>/dev/null
```

Данные узлов удаляются повторным запуском `RESET_CLUSTER=1 sudo ./scripts/03_cluster.sh`.

## Проверка готовности после исправлений

Политика соответствует заданию: rollover при **1 МБ ИЛИ 1 минуте**, удаление
по возрасту **10 минут**. ISM выполняется фоновыми задачами: порог не означает
удаление с точностью до секунды. Наблюдение реального переноса и удаления —
[`evidence/readiness-lifecycle.txt`](evidence/readiness-lifecycle.txt).
Проверка выполняется отдельно: `sudo bash scripts/11_verify_lifecycle.sh`
(до 20 минут, завершение с ошибкой при отсутствии rollover/warm/delete).

Результаты новых отрицательных проверок доступа —
[`evidence/readiness-rbac.txt`](evidence/readiness-rbac.txt).
Писатель не читает логи, не создаёт и не пишет в `logs-check`.
Читатель не имеет кластерных разрешений. Набор метрик проверен обращением
к экспортёру; права на документы и запись у мониторинга отсутствуют.
`run_all.sh` останавливается при первом сбое и сохраняет отдельный лог этапа.

Сквозная проверка доставки дополнительно проверяет `.errors == false` и
статус 201 каждого документа bulk-ответа: одного HTTP 200 недостаточно.
Уникальный запрос nginx найден в OpenSearch по точной URI, что подтверждает
весь путь nginx → JSON-файл → Fluent Bit → data stream.
Проверка метрик экспортёра выполняется после установки плагина на этапе 09;
этап RBAC не зависит от наличия плагина на чистом хосте.
