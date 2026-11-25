-- Нагрузочный сценарий wrk для лабораторной №3.
-- GET /products/{id} с последовательным обходом каталога 1..10000 по кругу.
--
-- Обход детерминирован (wrk запускается с -t1 — один поток, один счётчик),
-- поэтому первые 10 000 запросов после FLUSHDB гарантированно уникальны:
-- это чистые промахи кэша, каждый товар ровно один раз читается из
-- PostgreSQL. Дальше идут повторы — попадания в кэш.

wrk.method = "GET"
wrk.headers["Accept"] = "application/json"

local max_id = 10000
local counter = 0

function request()
  counter = counter + 1
  local id = ((counter - 1) % max_id) + 1
  return wrk.format("GET", "/products/" .. id)
end
