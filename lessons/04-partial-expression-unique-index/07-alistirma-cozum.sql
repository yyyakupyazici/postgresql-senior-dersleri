-- Ders 04 / 07 - Alıştırma çözümü (01-05'ten sonra çalıştır)
SET search_path = ders04;
SET max_parallel_workers_per_gather = 0;
\set ON_ERROR_STOP off
\echo '=== Q1 önce'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, customer_id, amount FROM orders WHERE status IN ('PENDING','FAILED') ORDER BY created_at LIMIT 50;
CREATE INDEX CONCURRENTLY orders_attention ON orders (created_at) WHERE status IN ('PENDING','FAILED');
ANALYZE orders;
\echo '=== Q1 sonra'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, customer_id, amount FROM orders WHERE status IN ('PENDING','FAILED') ORDER BY created_at LIMIT 50;
\echo '=== Aynı index dar sorguyu da karşılar (PENDING, kümenin elemanı)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, customer_id, amount FROM orders WHERE status = 'PENDING' ORDER BY created_at LIMIT 50;
SELECT pg_size_pretty(pg_relation_size('orders_attention')) AS size;

\echo '=== Q2: kupon kuralı'
CREATE UNIQUE INDEX CONCURRENTLY orders_coupon_once ON orders (customer_id, coupon_code)
    WHERE coupon_code IS NOT NULL AND status <> 'FAILED';
SELECT indexrelid::regclass, indisvalid FROM pg_index WHERE indexrelid = 'orders_coupon_once'::regclass;
DROP INDEX CONCURRENTLY orders_coupon_once;
\echo '--- mükerrerler'
SELECT count(*) AS mukerrer_satir FROM (
  SELECT row_number() OVER (PARTITION BY customer_id, coupon_code ORDER BY created_at) rn
  FROM orders WHERE coupon_code IS NOT NULL AND status <> 'FAILED') x WHERE rn > 1;
UPDATE orders o SET coupon_code = NULL FROM (
  SELECT id, row_number() OVER (PARTITION BY customer_id, coupon_code ORDER BY created_at) rn
  FROM orders WHERE coupon_code IS NOT NULL AND status <> 'FAILED') x WHERE x.id = o.id AND rn > 1;
CREATE UNIQUE INDEX CONCURRENTLY orders_coupon_once ON orders (customer_id, coupon_code)
    WHERE coupon_code IS NOT NULL AND status <> 'FAILED';
SELECT indexrelid::regclass, indisvalid, pg_size_pretty(pg_relation_size(indexrelid)) FROM pg_index WHERE indexrelid = 'orders_coupon_once'::regclass;
