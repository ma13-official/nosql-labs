#!/usr/bin/env bash
# Часть 3.1. Учебная страница nginx с логированием в формате JSON.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
require_root

install_page() {
  log "Установка страницы и конфигурации nginx"
  install -d -m 0755 /var/www/lab2
  install -m 0644 "${LAB_DIR}/nginx/index.html" /var/www/lab2/index.html
  install -m 0644 "${LAB_DIR}/nginx/json-log.conf" /etc/nginx/conf.d/lab2-json-log.conf
  install -m 0644 "${LAB_DIR}/nginx/lab2.conf" /etc/nginx/sites-available/lab2
  ln -sfn /etc/nginx/sites-available/lab2 /etc/nginx/sites-enabled/lab2
  rm -f /etc/nginx/sites-enabled/default
  ok "страница и конфигурация развёрнуты"
}

reload() {
  nginx -t >/dev/null || die "конфигурация nginx некорректна"
  systemctl enable nginx >/dev/null
  systemctl restart nginx
  ok "nginx перезапущен"
}

verify() {
  local code
  code="$(curl -sS -o /tmp/nginx_page.html -w '%{http_code}' "http://127.0.0.1:${NGINX_PORT}/")"
  [[ "${code}" == "200" ]] || die "страница недоступна, код ${code}"
  # Генерируем несколько запросов, чтобы появился JSON-лог.
  for i in 1 2 3; do curl -sS -o /dev/null "http://127.0.0.1:${NGINX_PORT}/?probe=${i}"; done
  sleep 1
  chmod 0644 /var/log/nginx/access.json 2>/dev/null || true
  usermod -aG adm fluent-bit 2>/dev/null || true

  log "Пример строки лога"
  head -1 /var/log/nginx/access.json | jq .
  ok "страница отвечает ${code}, JSON-лог пишется"
}

main() {
  install_page
  reload
  verify
}

main "$@"
