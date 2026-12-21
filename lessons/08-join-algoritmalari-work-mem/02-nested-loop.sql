-- Ders 08 / Bölüm 1: Nested loop
SET search_path = ders08, public;
SET max_parallel_workers_per_gather = 0;   -- planlar sade kalsın (paralellik: 05)
SET work_mem = '4MB';

\echo '=== A) Az satır x iyi index: nested loop evinde'
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.name, o.total FROM customers c JOIN orders o ON o.customer_id = c.id
WHERE c.id BETWEEN 1 AND 10;

\echo '=== B) Dış taraf büyüyünce planner hash join e geçer'
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.name, o.total FROM customers c JOIN orders o ON o.customer_id = c.id
WHERE c.id BETWEEN 1 AND 50000;

\echo '=== C) Aynı sorgu, zorla nested loop'
BEGIN;
SET LOCAL enable_hashjoin = off; SET LOCAL enable_mergejoin = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.name, o.total FROM customers c JOIN orders o ON o.customer_id = c.id
WHERE c.id BETWEEN 1 AND 50000;
ROLLBACK;

\echo '=== D) İçte index yoksa: payments.order_id. Planner hash e kaçar ama tüm tabloyu okur'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, p.amount FROM orders o JOIN payments p ON p.order_id = o.id
WHERE o.customer_id = 42;

\echo '=== E) FK index i eklenince'
CREATE INDEX payments_order_idx ON payments (order_id);
ANALYZE payments;
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, p.amount FROM orders o JOIN payments p ON p.order_id = o.id
WHERE o.customer_id = 42;

\echo '=== F) Memoize: tekrar eden anahtarlar için nested loop un önbelleği'
CREATE TABLE clicks AS
SELECT g AS id, (1 + (g * 7919::bigint) % 500)::bigint AS customer_id FROM generate_series(1, 100000) g;
ANALYZE clicks;
EXPLAIN (ANALYZE, BUFFERS)
SELECT k.id, c.name FROM clicks k JOIN customers c ON c.id = k.customer_id;
BEGIN;
SET LOCAL enable_memoize = off; SET LOCAL enable_hashjoin = off; SET LOCAL enable_mergejoin = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT k.id, c.name FROM clicks k JOIN customers c ON c.id = k.customer_id;
ROLLBACK;

\echo '=== G) Eşitlik olmayan koşul: hash ve merge kullanılamaz'
EXPLAIN
SELECT count(*) FROM customers a JOIN customers b ON a.id < b.id;
