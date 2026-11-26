#!/usr/bin/env bash
# Часть 3. Приложение: PostgreSQL с учебным каталогом и FastAPI-сервис,
# который читает каталог через кэш Redis (схема cache-aside).
#
#   клиент -> FastAPI :8000 -> Redis (product:{id}, TTL 300 с)
#                        \--> PostgreSQL shop.products при промахе
#
# Версия скрипта: lab3-redis (2026).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

setup_database() {
  log "Настройка PostgreSQL: база ${PG_DB}, пользователь ${PG_USER}"
  systemctl enable --now postgresql >/dev/null 2>&1 || true

  local i ready=""
  for ((i = 1; i <= 30; i++)); do
    ready="$(pg_isready -h 127.0.0.1 -p 5432 2>/dev/null || true)"
    [[ "${ready}" == *"accepting connections"* ]] && break
    sleep 1
  done
  [[ "${ready}" == *"accepting connections"* ]] || die "PostgreSQL не принимает подключения"

  if [[ "$(runuser -u postgres -- psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='${PG_USER}'")" != "1" ]]; then
    runuser -u postgres -- psql -qc \
      "CREATE ROLE ${PG_USER} LOGIN PASSWORD '${PG_PASSWORD}'"
    ok "роль ${PG_USER} создана"
  else
    ok "роль ${PG_USER} уже существует"
  fi

  if [[ "$(runuser -u postgres -- psql -tAc "SELECT 1 FROM pg_database WHERE datname='${PG_DB}'")" != "1" ]]; then
    runuser -u postgres -- psql -qc "CREATE DATABASE ${PG_DB} OWNER ${PG_USER}"
    ok "база ${PG_DB} создана"
  else
    ok "база ${PG_DB} уже существует"
  fi
}

deploy_app() {
  log "Развёртывание сервиса (uvicorn + зависимости)"
  install -d -m 0755 "${APP_HOME}"
  install -m 0644 "${LAB_DIR}/app/main.py" "${LAB_DIR}/app/seed.py" \
    "${LAB_DIR}/app/requirements.txt" "${APP_HOME}/"

  if [[ ! -x "${APP_VENV}/bin/python" ]]; then
    python3 -m venv "${APP_VENV}"
    ok "venv создан: ${APP_VENV}"
  fi
  "${APP_VENV}/bin/pip" install -q --disable-pip-version-check \
    -r "${APP_HOME}/requirements.txt"
  ok "зависимости установлены ($("${APP_VENV}/bin/pip" list --format=freeze 2>/dev/null | wc -l) пакетов)"

  # Окружение сервиса: DSN, адреса Sentinel, ACL-учётка приложения.
  # Файл читает systemd (EnvironmentFile) и seed.py через `source`:
  # значения с пробелами заключены в кавычки — иначе bash разобьёт DSN
  # на отдельные переменные (port=5432, dbname=shop, ...).
  cat > "${APP_ENV_FILE}" <<EOF
PG_DSN="host=127.0.0.1 port=5432 dbname=${PG_DB} user=${PG_USER} password=${PG_PASSWORD}"
SENTINEL_HOSTS=127.0.0.1:${SENTINEL_PORTS[0]},127.0.0.1:${SENTINEL_PORTS[1]},127.0.0.1:${SENTINEL_PORTS[2]}
SENTINEL_PASSWORD=${SENTINEL_PASSWORD}
MASTER_NAME=${MASTER_NAME}
REDIS_USER=${REDIS_APP_USER}
REDIS_PASSWORD=${REDIS_APP_PASSWORD}
CACHE_TTL_PRODUCT=${CACHE_TTL_PRODUCT}
CACHE_TTL_LIST=${CACHE_TTL_LIST}
EOF
  chown "root:${APP_USER}" "${APP_ENV_FILE}"
  chmod 0640 "${APP_ENV_FILE}"
  ok "окружение записано: ${APP_ENV_FILE}"
}

seed_catalog() {
  log "Наполнение каталога (${PRODUCT_COUNT} товаров)"
  set -a
  # shellcheck disable=SC1090
  source "${APP_ENV_FILE}"
  set +a
  PRODUCT_COUNT="${PRODUCT_COUNT}" "${APP_VENV}/bin/python" "${APP_HOME}/seed.py"
}

write_service() {
  log "systemd-юнит сервиса"
  cat > /etc/systemd/system/lab3-app.service <<EOF
[Unit]
Description=Сервис кэширования каталога (лаба 3)
After=network.target postgresql.service redis-lab3-primary.service
Wants=redis-lab3-primary.service

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
WorkingDirectory=${APP_HOME}
EnvironmentFile=${APP_ENV_FILE}
ExecStart=${APP_VENV}/bin/uvicorn main:app --host 0.0.0.0 --port ${APP_PORT} --loop uvloop --http httptools --log-level warning
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl reset-failed lab3-app >/dev/null 2>&1 || true
  systemctl enable lab3-app >/dev/null
  systemctl restart lab3-app
  ok "lab3-app.service запущен (:${APP_PORT})"
}

verify() {
  log "Проверка сервиса и кэширования"

  wait_http_code "http://127.0.0.1:${APP_PORT}/healthz" 200 60 || {
    journalctl -u lab3-app -n 40 --no-pager | tail -25 >&2
    die "healthz не отвечает 200"
  }
  ok "healthz: $(curl -sS "http://127.0.0.1:${APP_PORT}/healthz")"

  # Первый запрос — промах (SELECT + запись в Redis), второй — попадание.
  # Ключ мог закэшироваться на прошлом прогоне — очищаем ключ пробы,
  # чтобы замер был детерминированным (скрипт идемпотентен).
  local h1 m1 h2 m2 code
  rcli "${PRIMARY_PORT}" DEL "product:42" >/dev/null
  h1="$(app_metric cache_lookups_total '{result="hit"}')"
  m1="$(app_metric cache_lookups_total '{result="miss"}')"

  code="$(curl -sS -o /tmp/lab3_p1.json -w '%{http_code}' \
    "http://127.0.0.1:${APP_PORT}/products/42")"
  [[ "${code}" == "200" ]] || die "GET /products/42 -> ${code}"
  m2="$(app_metric cache_lookups_total '{result="miss"}')"
  [[ "$(awk -v a="${m1}" -v b="${m2}" 'BEGIN { print (b - a) }')" == "1" ]] ||
    die "первый запрос не учтён как промах (было ${m1}, стало ${m2})"

  code="$(curl -sS -o /tmp/lab3_p2.json -w '%{http_code}' \
    "http://127.0.0.1:${APP_PORT}/products/42")"
  [[ "${code}" == "200" ]] || die "повторный GET /products/42 -> ${code}"
  h2="$(app_metric cache_lookups_total '{result="hit"}')"
  [[ "$(awk -v a="${h1}" -v b="${h2}" 'BEGIN { print (b - a) }')" == "1" ]] ||
    die "повторный запрос не учтён как попадание (было ${h1}, стало ${h2})"
  ok "cache-aside: 1-й запрос — промах, 2-й — попадание (hit-счётчик +1)"

  # Товар действительно в кэше, с TTL.
  local ttl
  ttl="$(acli "${PRIMARY_PORT}" TTL "product:42" | tr -d '\\r')"
  [[ "${ttl}" =~ ^[0-9]+$ && "${ttl}" -gt 0 && "${ttl}" -le "${CACHE_TTL_PRODUCT}" ]] ||
    die "product:42 отсутствует в кэше или TTL некорректен (${ttl})"
  ok "product:42 в Redis с TTL ${ttl} с (< ${CACHE_TTL_PRODUCT})"
  ok "JSON из кэша: $(jq -c '{id, name, category, price}' /tmp/lab3_p2.json 2>/dev/null || head -c 120 /tmp/lab3_p2.json)"

  # Права приложения: за пределами product:* доступ закрыт.
  local denied
  denied="$(acli "${PRIMARY_PORT}" SET "other:key" "x" 2>&1 || true)"
  [[ "${denied}" == *"NOPERM"* ]] || die "ACL app не ограничивает ключи вне product:* (${denied})"
  ok "ACL app: запись в other:key отклонена (NOPERM)"

  # Список товаров (тоже кэшируется).
  code="$(curl -sS -o /tmp/lab3_list.json -w '%{http_code}' \
    "http://127.0.0.1:${APP_PORT}/products?category=books&limit=5")"
  [[ "${code}" == "200" ]] || die "GET /products?category=books -> ${code}"
  local n
  n="$(jq -r 'length' /tmp/lab3_list.json)"
  [[ "${n}" == "5" ]] || die "список books: ожидалось 5 товаров, получено ${n}"
  ok "GET /products?category=books&limit=5 -> 200, товаров: ${n}"

  # Несуществующий товар.
  code="$(curl -sS -o /dev/null -w '%{http_code}' \
    "http://127.0.0.1:${APP_PORT}/products/999999")"
  [[ "${code}" == "404" ]] || die "GET /products/999999 -> ${code}, ожидался 404"
  ok "GET /products/999999 -> 404"

  # Метрики на месте.
  curl -sS "http://127.0.0.1:${APP_PORT}/metrics" | grep -q '^cache_lookups_total' ||
    die "метрика cache_lookups_total недоступна"
  curl -sS "http://127.0.0.1:${APP_PORT}/metrics" | grep -q '^http_requests_total' ||
    die "HTTP-метрики instrumentator недоступны"
  ok "/metrics отдаёт кастомные и HTTP-метрики"
  ok "GET http://$(vm_ip):${APP_PORT}/products/1"
}

main() {
  setup_database
  deploy_app
  seed_catalog
  write_service
  verify
  ok "Сервис развёрнут: FastAPI :${APP_PORT} -> Redis -> PostgreSQL ${PG_DB}"
}

main "$@"
