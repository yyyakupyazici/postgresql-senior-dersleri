-- Ders 04 / 05 - Hangi sorguya hangi index: aynı sorgu, dört tasarım
SET search_path = ders04;
SET max_parallel_workers_per_gather = 0;
DROP INDEX IF EXISTS orders_big, orders_created, orders_pending_created;

\echo '=== Sorgu: müşterinin teslim edilmemiş siparişleri'
\set q 'SELECT id, amount, created_at FROM orders WHERE customer_id BETWEEN 1 AND 200 AND status <> ''DELIVERED'''

\echo '--- 1) (status)'
CREATE INDEX t1 ON orders (status);  ANALYZE orders;
EXPLAIN (ANALYZE, BUFFERS) :q;
SELECT pg_size_pretty(pg_relation_size('t1')) AS t1; DROP INDEX t1;
\echo '--- 2) (customer_id)'
CREATE INDEX t2 ON orders (customer_id);
EXPLAIN (ANALYZE, BUFFERS) :q;
SELECT pg_size_pretty(pg_relation_size('t2')) AS t2; DROP INDEX t2;
\echo '--- 3) (customer_id, status)'
CREATE INDEX t3 ON orders (customer_id, status);
EXPLAIN (ANALYZE, BUFFERS) :q;
SELECT pg_size_pretty(pg_relation_size('t3')) AS t3; DROP INDEX t3;
\echo '--- 4) (customer_id) WHERE status <> DELIVERED'
CREATE INDEX orders_open_customer ON orders (customer_id) WHERE status <> 'DELIVERED';
EXPLAIN (ANALYZE, BUFFERS) :q;
SELECT pg_size_pretty(pg_relation_size('orders_open_customer')) AS partial_size;

\echo '=== Partial index envanteri: boyut, kullanım, predicate'
SELECT pg_stat_force_next_flush();
SELECT s.indexrelname, pg_size_pretty(pg_relation_size(s.indexrelid)) AS size, s.idx_scan,
       i.indisunique AS uniq, i.indisvalid AS valid,
       pg_get_expr(i.indpred, i.indrelid) AS predicate,
       pg_get_expr(i.indexprs, i.indrelid) AS expression
FROM pg_stat_user_indexes s JOIN pg_index i USING (indexrelid)
WHERE s.schemaname = 'ders04' AND (i.indpred IS NOT NULL OR i.indexprs IS NOT NULL)
ORDER BY 1;
