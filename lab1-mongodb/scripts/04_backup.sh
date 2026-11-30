#!/usr/bin/env bash
# Часть 3. Резервное копирование MongoDB.
# Использование:
#   ./04_backup.sh one    # одна учебная база study_shop
#   ./04_backup.sh all    # все базы
#   ./04_backup.sh list   # список копий
# Каждая копия складывается в отдельный каталог с UTC-меткой, старые копии
# удаляются по правилу BACKUP_RETENTION (по умолчанию 5).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
require_mongosh
command -v mongodump >/dev/null || die "mongodump не найден (пакет mongodb-database-tools)"

ACTION="${1:-one}"

prune_old() {
  local dirs=() total
  mapfile -t dirs < <(find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort)
  total="${#dirs[@]}"
  if (( total > BACKUP_RETENTION )); then
    local remove=$((total - BACKUP_RETENTION))
    for ((i = 0; i < remove; i++)); do
      log "Ротация: удаляю старую копию $(basename "${dirs[$i]}")"
      rm -rf "${dirs[$i]}"
    done
  fi
}

make_backup() {
  local mode="$1" stamp base dir archive suffix=1
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  base="${BACKUP_ROOT}/${stamp}-${mode}"
  dir="${base}"
  # Даже две копии в одну секунду не должны перезаписывать друг друга.
  while [[ -e "${dir}" ]]; do
    dir="${base}-${suffix}"
    suffix=$((suffix + 1))
  done
  archive="${dir}/${mode}.archive.gz"
  mkdir -p "${dir}"

  log "Создание резервной копии (${mode}) -> ${archive}"
  if [[ "${mode}" == "one" ]]; then
    mongodump --uri="${MONGO_TOOLS_URI}" --db=study_shop --gzip --archive="${archive}"
  else
    mongodump --uri="${MONGO_TOOLS_URI}" --gzip --archive="${archive}"
  fi

  {
    printf 'created_at=%s\n' "${stamp}"
    printf 'mode=%s\n' "${mode}"
    printf 'archive=%s\n' "$(basename "${archive}")"
    printf 'size_bytes=%s\n' "$(stat -c%s "${archive}")"
    printf 'sha256=%s\n' "$(sha256sum "${archive}" | cut -d' ' -f1)"
    printf 'collections:\n'
    mongo_admin --eval '
      db.getSiblingDB("study_shop").getCollectionNames().sort()
        .forEach((c) => print("  study_shop." + c));
      db.getSiblingDB("study_logs").getCollectionNames().sort()
        .forEach((c) => print("  study_logs." + c));
    '
  } > "${dir}/manifest.txt"

  ok "Копия создана: $(du -h "${archive}" | cut -f1)"
  prune_old
}

list_backups() {
  [[ -d "${BACKUP_ROOT}" ]] || die "Каталог копий ${BACKUP_ROOT} не существует"
  printf '%-26s %-6s %-10s %s\n' "BACKUP" "MODE" "SIZE" "ARCHIVE"
  find "${BACKUP_ROOT}" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort |
    while read -r dir; do
      local archive
      archive="$(find "${dir}" -maxdepth 1 -name '*.archive.gz' | head -1)"
      printf '%-26s %-6s %-10s %s\n' \
        "$(basename "${dir}")" \
        "$(awk -F= '/^mode=/{print $2}' "${dir}/manifest.txt" 2>/dev/null || echo '?')" \
        "$(du -h "${archive}" | cut -f1)" \
        "$(basename "${archive}")"
    done
}

case "${ACTION}" in
  one|all) make_backup "${ACTION}" ;;
  list) list_backups ;;
  *) die "Неизвестное действие: ${ACTION}. Доступно: one|all|list" ;;
esac
