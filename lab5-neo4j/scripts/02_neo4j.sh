#!/usr/bin/env bash
# Загрузка размеченного графа и проверка реальных Cypher-запросов.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
wait_neo4j 120 || die "Neo4j недоступен"
python3 "${LAB_DIR}/app/load.py"
ok "Граф загружен, детектор и отрицательные случаи проверены"
