#!/usr/bin/env bash
# Общие функции и переменные для скриптов лабораторной работы №1.
# Подключается через `source` из остальных скриптов.

set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${LAB_DIR}/.env"

if [[ -f "${ENV_FILE}" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
fi

MONGO_HOST="${MONGO_HOST:-127.0.0.1}"
MONGO_PORT="${MONGO_PORT:-27017}"
MONGO_ADMIN_USER="${MONGO_ADMIN_USER:-admin}"
MONGO_ADMIN_PASSWORD="${MONGO_ADMIN_PASSWORD:-LabAdmin2026}"
MONGO_EXPORTER_USER="${MONGO_EXPORTER_USER:-exporter}"
MONGO_EXPORTER_PASSWORD="${MONGO_EXPORTER_PASSWORD:-Exporter2026}"
MONGO_EXPORTER_PORT="${MONGO_EXPORTER_PORT:-9216}"
BACKUP_RETENTION="${BACKUP_RETENTION:-5}"

MONGO_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASSWORD}@${MONGO_HOST}:${MONGO_PORT}/admin?authSource=admin"
# Для mongodump/mongorestore база в URI не указывается: её задаёт --db/--nsInclude.
MONGO_TOOLS_URI="mongodb://${MONGO_ADMIN_USER}:${MONGO_ADMIN_PASSWORD}@${MONGO_HOST}:${MONGO_PORT}/?authSource=admin"
BACKUP_ROOT="${BACKUP_ROOT:-${LAB_DIR}/backups}"

log()  { printf '\n\033[1;34m[%s]\033[0m %s\n' "$(date -u +%H:%M:%SZ)" "$*"; }
ok()   { printf '\033[1;32m  OK\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m WARN\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m FAIL\033[0m %s\n' "$*" >&2; exit 1; }

require_root() {
  [[ "${EUID}" -eq 0 ]] || die "Скрипт нужно запускать от root (или через sudo)."
}

require_mongosh() {
  command -v mongosh >/dev/null 2>&1 || die "mongosh не найден. Сначала выполните 01_bootstrap.sh."
}

# Выполнить команду/файл mongosh от имени администратора.
mongo_admin() {
  mongosh "${MONGO_URI}" --quiet "$@"
}

# Дождаться, пока mongod начнёт отвечать на ping.
wait_for_mongo() {
  local attempts="${1:-30}"
  for _ in $(seq 1 "${attempts}"); do
    if mongosh "${MONGO_URI}" --quiet --eval 'db.runCommand({ping:1}).ok' 2>/dev/null | grep -q '^1$'; then
      return 0
    fi
    sleep 1
  done
  return 1
}
