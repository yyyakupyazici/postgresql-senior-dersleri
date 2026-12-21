-- Ders 08 / Bölüm 4: work_mem
SET search_path = ders08, public;
SET max_parallel_workers_per_gather = 0;

\echo '=== A) Sort: 4MB'
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT id, total FROM orders WHERE created_at < '2026-03-01' ORDER BY total;
\echo '=== A2) Sort: 64MB'
SET work_mem = '64MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT id, total FROM orders WHERE created_at < '2026-03-01' ORDER BY total;
\echo '=== A3) LIMIT: top-N, 4MB bile fazla'
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT id, total FROM orders WHERE created_at < '2026-03-01' ORDER BY total LIMIT 20;

\echo '=== B) GROUP BY, 4MB: planner index sırasını seçer'
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT customer_id, count(*), sum(total) FROM orders GROUP BY customer_id;
\echo '=== B2) 4MB, index yolu kapalı: HashAggregate diske taşar'
BEGIN; SET LOCAL enable_indexscan = off; SET LOCAL enable_sort = off;
EXPLAIN (ANALYZE, BUFFERS) SELECT customer_id, count(*), sum(total) FROM orders GROUP BY customer_id;
ROLLBACK;
\echo '=== B3) 64MB'
SET work_mem = '64MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT customer_id, count(*), sum(total) FROM orders GROUP BY customer_id;

\echo '=== C) Bir sorgu, birden fazla düğüm: bütçe düğüm başına'
SET work_mem = '64MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.name, count(*) AS adet, sum(o.total) AS ciro
FROM orders o JOIN customers c ON c.id = o.customer_id
GROUP BY c.id, c.name ORDER BY ciro DESC;

\echo '=== D) Paralel: hash bütçesi süreç sayısıyla çarpılır'
SET work_mem = '4MB'; SET max_parallel_workers_per_gather = 2;
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(c.name), sum(o.total) FROM orders o JOIN customers c ON c.id = o.customer_id;
SET max_parallel_workers_per_gather = 0;

\echo '=== E) SET LOCAL: sadece bu transaction'
BEGIN; SET LOCAL work_mem = '64MB'; SHOW work_mem; COMMIT; SHOW work_mem;

\echo '=== F) Kim temp yazıyor?'
SELECT pg_stat_force_next_flush();
SELECT datname, temp_files, pg_size_pretty(temp_bytes) AS temp FROM pg_stat_database WHERE datname = current_database();
