#!/usr/bin/env bash
# run_all.sh — последовательный запуск всех этапов лабораторной №3 (Redis)

set -euo pipefail

cd "$(dirname "$0")/.."

echo "=== Лабораторная №3: Redis ==="
echo "Начало прогона: $(date)"
echo ""

section() { echo -e "\n🔧 $1"; }

section "Этап 1: Bootstrap (установка и запуск)"
bash scripts/01_bootstrap.sh | tee evidence/stage-01-bootstrap.txt

section "Этап 2: Настройка структур данных"
bash scripts/02_redis.sh | tee evidence/stage-02-structure.txt

section "Этап 3: Advanced операции"
bash scripts/03_redis.sh | tee evidence/stage-03-advanced.txt

section "Этап 4: Аналитика"
bash scripts/04_redis.sh | tee evidence/stage-04-analytics.txt

section "Этап 5: Grafana дашборд"
bash scripts/05_dashboard.sh | tee evidence/stage-05-grafana.txt

echo ""
echo "=== Прогон завершен: $(date) ==="
echo "Результаты в evidence/"
echo "График доступен по адресу http://<host>:3000 (default: admin / Lab_Grafana_2026)"