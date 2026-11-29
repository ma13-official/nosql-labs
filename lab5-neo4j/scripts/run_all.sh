#!/usr/bin/env bash
set -euo pipefail
LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "${LAB_DIR}/evidence"
for script in 01_bootstrap 02_neo4j 03_exporter 04_prometheus 06_bench 05_grafana; do
  printf '\n=== %s %s ===\n' "$(date -u +%FT%TZ)" "${script}"
  bash "${LAB_DIR}/scripts/${script}.sh" 2>&1 | tee "${LAB_DIR}/evidence/stage-${script}.txt"
done
printf '\nВсе этапы выполнены успешно\n'
