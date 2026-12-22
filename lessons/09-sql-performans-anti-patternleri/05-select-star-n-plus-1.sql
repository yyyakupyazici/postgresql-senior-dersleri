-- Ders 09 / Bölüm 4: SELECT * ve N+1
SET search_path = ders09, public;
SET max_parallel_workers_per_gather = 0;

-- A) SELECT *: covering index (customer_id, created_at) INCLUDE (status, total) boşa gider
--    2.000 müşterinin sipariş özeti (~20.000 satır)
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT customer_id, created_at, status, total FROM orders WHERE customer_id BETWEEN 1 AND 2000;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM orders WHERE customer_id BETWEEN 1 AND 2000;

--    Ağa giden veri: satır başına bayt
SELECT pg_size_pretty(sum(pg_column_size(ROW(customer_id, created_at, status, total)))) AS sadece_gerekenler,
       pg_size_pretty(sum(pg_column_size(o.*)))                                       AS select_yildiz
FROM orders o WHERE customer_id BETWEEN 1 AND 2000;

--    İstemci tarafı süre (psql sonucu çekip atıyor): \timing ile
\timing on
\o /dev/null
SELECT customer_id, created_at, status, total FROM orders WHERE customer_id BETWEEN 1 AND 20000;
SELECT * FROM orders WHERE customer_id BETWEEN 1 AND 20000;
\o
\timing off

-- B) N+1: "100 müşteriyi ve siparişlerini listele"
SELECT pg_stat_statements_reset();
\o /dev/null
-- 1 sorgu: müşteriler
SELECT id, email FROM customers WHERE city = 'city42' ORDER BY id LIMIT 100;
-- +N sorgu: her müşteri için ayrı (ORM'de lazy collection'a dokunmak tam olarak budur)
SELECT format('SELECT id, status, total FROM ders09.orders WHERE customer_id = %s', id)
FROM customers WHERE city = 'city42' ORDER BY id LIMIT 100 \gexec
-- Doğrusu: tek seferde, id listesiyle
SELECT customer_id, id, status, total FROM orders
WHERE customer_id = ANY (ARRAY(SELECT id FROM customers WHERE city = 'city42' ORDER BY id LIMIT 100));
\o
SELECT left(regexp_replace(query, '\s+', ' ', 'g'), 70) AS sorgu, calls,
       round(total_exec_time::numeric, 2) AS toplam_ms, rows
FROM pg_stat_statements
WHERE query ~ 'ders09\.orders WHERE customer_id = \$1|customer_id = ANY|FROM customers WHERE city'
ORDER BY calls DESC;
