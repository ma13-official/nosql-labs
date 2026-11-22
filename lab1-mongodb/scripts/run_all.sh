#!/usr/bin/env bash
# Полный прогон лабораторной работы №1 на чистой Ubuntu VM.
# Запускать от root из каталога lab1-mongodb: ./scripts/run_all.sh

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

./scripts/01_bootstrap.sh
./scripts/02_service.sh status
./scripts/02_service.sh restart
./scripts/03_roles_users.sh
./scripts/04_backup.sh one
./scripts/04_backup.sh all
./scripts/05_restore.sh
./scripts/06_monitoring.sh
./scripts/07_loadtest.sh

printf '\n\033[1;32mЛаба 1 развёрнута. Grafana: http://<host>:3000\033[0m\n'
