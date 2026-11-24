#!/usr/bin/env bash
# Реальная проверка времени rollover, warm и удаления одного нового индекса.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root
policy="$(os_curl_auth node1 '/_plugins/_ism/policies/logs-ism' "$(admin_creds)")"
jq -e '.policy.states[0].actions[1].rollover.min_primary_shard_size == "1mb" and .policy.states[0].actions[1].rollover.min_index_age == "1m" and .policy.states[1].transitions[0].conditions.min_index_age == "10m"' <<< "${policy}" >/dev/null || die "Пороги политики отличаются от задания"
expect_status "новый индекс для проверки" "$(os_api POST '/logs/_rollover' '{}')"
index="$(jq -r '.new_index' "${OS_API_BODY_FILE}")"
[[ "${index}" == .ds-logs-* ]] || die "rollover не вернул backing index"
# Минимальная нагрузка: time-based rollover должен работать и без 1 МБ.
curl -fsS 'http://127.0.0.1/?lifecycle=readiness' >/dev/null
created="$(date -u +%FT%TZ)"
printf 'index=%s started=%s rollover_policy=1mb_OR_1m retention_policy=10m\n' "${index}" "${created}"
rolled=0; warm=0; deleted=0
for ((i=0; i<80; i++)); do
  streams="$(os_curl_auth node1 '/_data_stream/logs' "$(admin_creds)")"
  write="$(jq -r '.data_streams[0].indices[-1].index_name' <<< "${streams}")"
  if [[ "${write}" != "${index}" && "${rolled}" == 0 ]]; then
    rolled=1; printf '%s rollover observed: %s -> %s\n' "$(date -u +%FT%TZ)" "${index}" "${write}"
  fi
  code="$(os_api GET "/${index}")"
  if [[ "${code}" == 404 ]]; then
    deleted=1; printf '%s deletion observed: %s\n' "$(date -u +%FT%TZ)" "${index}"; break
  fi
  node="$(os_curl_auth node1 "/_cat/shards/${index}?format=json&h=node" "$(admin_creds)" | jq -r '.[0].node // ""')"
  if [[ "${node}" == node3 && "${warm}" == 0 ]]; then
    warm=1; printf '%s warm allocation observed: node3\n' "$(date -u +%FT%TZ)"
  fi
  sleep 15
done
[[ "${rolled}" == 1 && "${warm}" == 1 && "${deleted}" == 1 ]] || die "Не подтверждён весь lifecycle: rollover=${rolled}, warm=${warm}, delete=${deleted}"
ok "Пороги 1 МБ/1 мин/10 мин, rollover, hot -> warm и удаление проверены"
