#!/usr/bin/env bash
# 03_scripts.sh — примеры запросов к OpenSearch

set -euo pipefail

export_env

section "1. Общее количество документов"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_count" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" | jq '.'

section "2. Распределение по статусу"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "status_counts": {
        "terms": { "field": "status" }
      }
    }
  }' | jq '.'

section "3. Топ-5 пользователей по сумме заказов"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "top_users": {
        "terms": { "field": "user_id", "size": 5 },
        "aggs": {
          "total_amount": { "sum": { "field": "amount" } }
        }
      }
    }
  }' | jq '.'

section "4. Средний чек по категориям"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "avg_by_category": {
        "terms": { "field": "category", "size": 5 },
        "aggs": {
          "avg_amount": { "avg": { "field": "amount" } }
        }
      }
    }
  }' | jq '.'

section "5. Заказы за последние 24 часа"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "query": {
      "range": {
        "created_at": {
          "gte": "now-24h"
        }
      }
    },
    "size": 5
  }' | jq '.'

section "6. Пример сортировки и фильтрации"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "query": {
      "bool": {
        "must": [{ "term": { "status": "delivered" } }],
        "filter": [{"range": {"amount": {"gt": 1000}}}]
      }
    },
    "sort": [{"amount": "desc"}],
    "size": 5
  }' | jq '.'

echo "✅ OpenSearch scripts complete"