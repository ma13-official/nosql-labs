#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
export BENCH_PROM_DIR
python3 "${LAB_DIR}/app/bench.py"
curl -fsS 'http://127.0.0.1:9104/metrics' > "${EVIDENCE_DIR}/exporter.txt"
ok "Бенчмарк: три уровня конкуренции, ошибок нет, p95 <= 2 с"
