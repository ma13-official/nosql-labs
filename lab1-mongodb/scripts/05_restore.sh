#!/usr/bin/env bash
# Часть 3. Восстановление данных после удаления учебной коллекции.
# Использование: ./05_restore.sh [путь к *.archive.gz]
# По умолчанию берётся самая свежая копия одной базы (mode=one).
# Демонстрация: удаляем study_shop.orders, затем восстанавливаем только её.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
require_mongosh
command -v mongorestore >/dev/null || die "mongorestore не найден (пакет mongodb-database-tools)"

ARCHIVE="${1:-}"
if [[ -z "${ARCHIVE}" ]]; then
  ARCHIVE="$(find "${BACKUP_ROOT}" -mindepth 2 -maxdepth 2 -name 'one.archive.gz' | sort | tail -1)"
fi
[[ -f "${ARCHIVE}" ]] || die "Архив не найден: ${ARCHIVE:-<пусто>}. Сначала выполните 04_backup.sh one"

count_orders() {
  mongo_admin --eval 'print(db.getSiblingDB("study_shop").orders.countDocuments({}))'
}

indexes_orders() {
  mongo_admin --eval '
    db.getSiblingDB("study_shop").orders.getIndexes()
      .forEach((i) => print(`  ${i.name}: ${JSON.stringify(i.key)}`));
  '
}

log "Используется архив: ${ARCHIVE}"
printf 'orders до удаления: %s\n' "$(count_orders)"

log "Удаление коллекции study_shop.orders (имитация потери данных)"
mongo_admin --eval 'db.getSiblingDB("study_shop").orders.drop(); print("collection study_shop.orders dropped")'
printf 'orders после удаления: %s\n' "$(count_orders)"

log "Восстановление только study_shop.orders из архива"
mongorestore --uri="${MONGO_TOOLS_URI}" --gzip --archive="${ARCHIVE}" \
  --nsInclude='study_shop.orders' --drop

restored="$(count_orders)"
printf 'orders после восстановления: %s\n' "${restored}"
indexes_orders

[[ "${restored}" -gt 0 ]] || die "Восстановление не дало данных"
ok "Коллекция восстановлена, документов: ${restored}"
