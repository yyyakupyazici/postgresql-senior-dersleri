-- Ders 08 / Bölüm 3: Merge join
SET search_path = ders08, public;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';

\echo '=== A) İki taraf da index ten sıralı gelir'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(p.amount) FROM orders o JOIN payments p ON p.order_id = o.id;

\echo '=== B) Aynı sorgu, merge kapalı: hash join'
BEGIN;
SET LOCAL enable_mergejoin = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(p.amount) FROM orders o JOIN payments p ON p.order_id = o.id;
ROLLBACK;

\echo '=== C) ORDER BY join anahtarı + LIMIT: merge erken durur'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, p.amount FROM orders o JOIN payments p ON p.order_id = o.id ORDER BY o.id LIMIT 1000;

\echo '=== D) Fiziksel sıra dağınıksa: orders.customer_id üzerinden merge'
BEGIN;
SET LOCAL enable_hashjoin = off; SET LOCAL enable_nestloop = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(c.name), sum(o.total) FROM orders o JOIN customers c ON c.id = o.customer_id;
ROLLBACK;
