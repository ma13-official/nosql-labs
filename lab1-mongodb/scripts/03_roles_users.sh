#!/usr/bin/env bash
# Часть 2. Создание ролей/пользователей и проверка фактических прав.
# Использование: ./03_roles_users.sh

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
require_mongosh

log "Применение ролевой модели"
mongo_admin --file "${LAB_DIR}/mongosh/roles.js"

USER_URI() {
  local user="$1" pass="$2"
  printf 'mongodb://%s:%s@%s:%s/?authSource=admin' "${user}" "${pass}" "${MONGO_HOST}" "${MONGO_PORT}"
}

# check <ожидание ALLOWED|DENIED> <подпись> <пользователь> <пароль> <js>
check() {
  local expected="$1" label="$2" user="$3" pass="$4" js="$5" out result
  out="$(mongosh "$(USER_URI "${user}" "${pass}")" --quiet --eval "
    try { ${js}; print('RESULT:ALLOWED'); }
    catch (e) { print('RESULT:DENIED:' + (e.codeName || e.message)); }
  " 2>&1)"
  result="$(grep -o 'RESULT:[A-Z]*' <<<"${out}" | head -1 | cut -d: -f2)"

  if [[ "${result}" == "${expected}" ]]; then
    ok "${label}: ${result} (ожидалось ${expected})"
  else
    printf '%s\n' "${out}" >&2
    die "${label}: получено '${result}', ожидалось '${expected}'"
  fi
}

log "Проверка прав пользователей (реальные подключения)"
check ALLOWED "shop_reader читает study_shop.products" shop_reader Shop_reader2026 \
  'db.getSiblingDB("study_shop").products.findOne()'
check DENIED "shop_reader не может писать в study_shop.products" shop_reader Shop_reader2026 \
  'db.getSiblingDB("study_shop").products.insertOne({sku:"DENIED"})'

check ALLOWED "shop_writer пишет в study_shop.scratch" shop_writer Shop_writer2026 \
  'db.getSiblingDB("study_shop").scratch.insertOne({check:true})'
check ALLOWED "shop_writer удаляет свою запись" shop_writer Shop_writer2026 \
  'db.getSiblingDB("study_shop").scratch.deleteOne({check:true})'

check ALLOWED "support_agent обновляет tickets" support_agent Support_agent2026 \
  'db.getSiblingDB("study_shop").tickets.updateOne({}, {$set:{priority:"normal"}})'
check DENIED "support_agent не может удалить коллекцию tickets" support_agent Support_agent2026 \
  'db.getSiblingDB("study_shop").tickets.drop()'

check ALLOWED "orders_reader читает только study_shop.orders" orders_reader Orders_reader2026 \
  'db.getSiblingDB("study_shop").orders.findOne()'
check DENIED "orders_reader не видит study_shop.products" orders_reader Orders_reader2026 \
  'db.getSiblingDB("study_shop").products.findOne()'

check ALLOWED "log_ingest пишет в study_logs.events" log_ingest Log_ingest2026 \
  'db.getSiblingDB("study_logs").events.insertOne({level:"INFO", service:"lab", message:"access check", ts:new Date()})'
check DENIED "log_ingest не может читать study_logs.events" log_ingest Log_ingest2026 \
  'db.getSiblingDB("study_logs").events.findOne()'

mongo_admin --eval 'db.getSiblingDB("study_shop").scratch.drop(); print("scratch collection cleaned")'
ok "Все проверки прав пройдены"
