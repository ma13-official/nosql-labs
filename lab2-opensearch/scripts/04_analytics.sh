#!/usr/bin/env bash
# 04_analytics.sh — аналитика на основе OpenSearch

set -euo pipefail

export_env

section "Аналитика: воронка конверсии"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "total": { "value_count": { "field": "order_id" } },
      "delivered": {
        "bucket_selector": {
          "buckets_path": {"delivered": "_count"},
          "filter": { "term": { "status": "delivered" } }
        }
      }
    }
  }' | jq '.'

section "Аналитика: выручка по дням"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "daily_revenue": {
        "date_histogram": {
          "field": "created_at",
          "fixed_interval": "1d"
        },
        "aggs": {
          "revenue": { "sum": { "field": "amount" } },
          "order_count": { "value_count": { "field": "order_id" } }
        }
      }
    }
  }' | jq '.'

section "Аналитика: пользователи с большим чеком"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "high_spenders": {
        "terms": { "field": "user_id", "size": 10 },
        "aggs": {
          "total_spent": { "sum": { "field": "amount" } },
          "order_count": { "value_count": { "field": "order_id" } }
        }
      }
    }
  }' | jq '.'

section "Аналитика: топ категорий по выручке"
curl -s "http://localhost:${OPENSEARCH_PORT_HTTP}/${OPENSEARCH_INDEX}/_search" \
  -H "Content-Type: application/json" \
  -u "${OPENSEARCH_ADMIN_USER}:${OPENSEARCH_ADMIN_PASSWORD}" \
  -d '{
    "size": 0,
    "aggs": {
      "top_categories": {
        "terms": { "field": "category", "size": 5 },
        "aggs": {
          "revenue": { "sum": { "field": "amount" } }
        }
      }
    }
  }' | jq '.'

echo "✅ OpenSearch analytics complete"