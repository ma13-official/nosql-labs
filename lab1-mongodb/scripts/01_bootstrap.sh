#!/usr/bin/env bash
# Часть 1. Подготовка хоста и развёртывание MongoDB без Docker.
# Поддерживается Ubuntu 22.04/24.04 (amd64/arm64), запуск от root.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

MONGO_VERSION="${MONGO_VERSION:-8.0}"
MONGO_CONF="/etc/mongod.conf"
MONGO_REPO_LIST="/etc/apt/sources.list.d/mongodb-org-${MONGO_VERSION}.list"
MONGO_KEYRING="/usr/share/keyrings/mongodb-server-${MONGO_VERSION}.gpg"

detect_codename() {
  if command -v lsb_release >/dev/null 2>&1; then
    lsb_release -cs
  else
    . /etc/os-release && echo "${UBUNTU_CODENAME:-${VERSION_CODENAME}}"
  fi
}

install_mongodb() {
  log "Установка зависимостей и официального репозитория MongoDB ${MONGO_VERSION}"
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    ca-certificates curl gnupg lsb-release jq >/dev/null

  local codename arch
  codename="$(detect_codename)"
  arch="$(dpkg --print-architecture)"

  curl -fsSL "https://www.mongodb.org/static/pgp/server-${MONGO_VERSION}.asc" \
    | gpg --dearmor --yes -o "${MONGO_KEYRING}"
  chmod 0644 "${MONGO_KEYRING}"

  echo "deb [ arch=${arch} signed-by=${MONGO_KEYRING} ] https://repo.mongodb.org/apt/ubuntu ${codename}/mongodb-org/${MONGO_VERSION} multiverse" \
    > "${MONGO_REPO_LIST}"

  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    mongodb-org mongodb-mongosh mongodb-database-tools >/dev/null

  ok "Установлены: $(mongod --version | head -1)"
}

write_config() {
  local auth_mode="$1"
  log "Запись ${MONGO_CONF} (authorization: ${auth_mode})"
  install -d -m 0755 /var/lib/mongodb /var/log/mongodb
  cat > "${MONGO_CONF}" <<EOF
# Управляется скриптом lab1-mongodb/scripts/01_bootstrap.sh
storage:
  dbPath: /var/lib/mongodb
systemLog:
  destination: file
  logAppend: true
  path: /var/log/mongodb/mongod.log
net:
  port: ${MONGO_PORT}
  bindIp: ${MONGO_HOST}
processManagement:
  timeZoneInfo: /usr/share/zoneinfo
security:
  authorization: ${auth_mode}
EOF
  chown -R mongodb:mongodb /var/lib/mongodb /var/log/mongodb
}

restart_mongod() {
  systemctl restart mongod
  systemctl enable mongod >/dev/null
}

ping_local() {
  mongosh "mongodb://127.0.0.1:${MONGO_PORT}/admin" --quiet \
    --eval 'db.runCommand({ping:1}).ok' 2>/dev/null | grep -q '^1$'
}

create_admin_and_seed() {
  log "Создание администратора и учебных баз"
  ADMIN_PASSWORD="${MONGO_ADMIN_PASSWORD}" ADMIN_USER="${MONGO_ADMIN_USER}" \
  mongosh "mongodb://127.0.0.1:${MONGO_PORT}/admin" --quiet --eval '
    const user = process.env.ADMIN_USER;
    if (!db.getUser(user)) {
      db.createUser({
        user: user,
        pwd: process.env.ADMIN_PASSWORD,
        roles: [{ role: "root", db: "admin" }]
      });
      print(`created admin user: ${user}`);
    } else {
      print(`admin user already exists: ${user}`);
    }
  '

  mongosh "mongodb://127.0.0.1:${MONGO_PORT}/study_shop" --quiet \
    --file "${LAB_DIR}/mongosh/seed.js"
}

main() {
  install_mongodb

  if systemctl is-active --quiet mongod && grep -q 'authorization: enabled' "${MONGO_CONF}" 2>/dev/null; then
    log "MongoDB уже настроена с авторизацией, повторная инициализация не требуется"
    systemctl enable mongod >/dev/null
    return
  fi

  write_config "disabled"
  restart_mongod
  for _ in $(seq 1 30); do ping_local && break; sleep 1; done
  ping_local || die "mongod не отвечает на ping"

  create_admin_and_seed

  write_config "enabled"
  restart_mongod
  wait_for_mongo 30 || die "mongod не отвечает после включения авторизации"
  ok "MongoDB развёрнута, авторизация включена, автозапуск включён"
}

main "$@"
