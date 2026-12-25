-- Ders 12 — 5. Grup başına top-N: window vs LATERAL vs DISTINCT ON
SET search_path = ders12;
\pset pager off

\echo '=== L1: 286 müşterinin son 3 siparişi — window function ile ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT *
FROM (
    SELECT o.customer_id, o.id, o.amount, o.created_at,
           row_number() OVER (PARTITION BY o.customer_id ORDER BY o.created_at DESC) AS rn
    FROM customers c JOIN orders o ON o.customer_id = c.id
    WHERE c.region = 'ege' AND c.segment = 'kurumsal'
) t
WHERE rn <= 3;

\echo '=== L2: aynısı LATERAL + LIMIT ile ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT c.id AS customer_id, o.id, o.amount, o.created_at
FROM customers c
CROSS JOIN LATERAL (
    SELECT id, amount, created_at
    FROM orders
    WHERE customer_id = c.id
    ORDER BY created_at DESC
    LIMIT 3
) o
WHERE c.region = 'ege' AND c.segment = 'kurumsal';

\echo '=== L3: BÜTÜN müşteriler (100k) — window ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*), sum(amount) FROM (
    SELECT customer_id, id, amount,
           row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC) AS rn
    FROM orders
) t WHERE rn <= 3;

\echo '=== L4: BÜTÜN müşteriler (100k) — LATERAL ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*), sum(o.amount)
FROM customers c
CROSS JOIN LATERAL (
    SELECT id, amount FROM orders WHERE customer_id = c.id ORDER BY created_at DESC LIMIT 3
) o;

\echo '=== L5: L3, ama index yokken (Sort + work_mem) ==='
BEGIN;
DROP INDEX orders_customer_created_idx;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*), sum(amount) FROM (
    SELECT customer_id, id, amount,
           row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC) AS rn
    FROM orders
) t WHERE rn <= 3;
ROLLBACK;

\echo '=== L6: her müşterinin SON siparişi: DISTINCT ON ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*), sum(amount) FROM (
    SELECT DISTINCT ON (customer_id) customer_id, id, amount, created_at
    FROM orders
    ORDER BY customer_id, created_at DESC
) t;

\echo '=== L6b: aynısı LATERAL LIMIT 1 ile ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*), sum(o.amount)
FROM customers c
CROSS JOIN LATERAL (
    SELECT amount FROM orders WHERE customer_id = c.id ORDER BY created_at DESC LIMIT 1
) o;

\echo '=== L7: LEFT JOIN LATERAL ... ON true: siparişi olmayan müşteri de gelsin ==='
BEGIN;
INSERT INTO customers VALUES (100001, 'yeni-musteri', 'ege', 'bireysel', now());
SELECT c.id, o.id AS son_siparis, o.created_at
FROM customers c
LEFT JOIN LATERAL (
    SELECT id, created_at FROM orders WHERE customer_id = c.id ORDER BY created_at DESC LIMIT 1
) o ON true
WHERE c.id IN (4242, 100001);
-- CROSS JOIN LATERAL olsaydı 100001 hiç gelmezdi:
SELECT count(*) AS cross_join_lateral_satir
FROM customers c
CROSS JOIN LATERAL (
    SELECT id FROM orders WHERE customer_id = c.id ORDER BY created_at DESC LIMIT 1
) o
WHERE c.id IN (4242, 100001);
ROLLBACK;

\echo '=== L8: "loose index scan" emülasyonu: recursive CTE ile index üzerinde atlama ==='
-- Senaryo: customers tablosu yok/erişilemez, orders içindeki farklı customer_id'ler lazım.
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(DISTINCT customer_id) FROM orders;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
WITH RECURSIVE ids AS (
    (SELECT customer_id FROM orders ORDER BY customer_id LIMIT 1)
  UNION ALL
    SELECT (SELECT o.customer_id FROM orders o
            WHERE o.customer_id > ids.customer_id
            ORDER BY o.customer_id LIMIT 1)
    FROM ids
    WHERE ids.customer_id IS NOT NULL
)
SELECT count(customer_id) FROM ids;

\echo '=== L9: aynı teknik az sayıda farklı değerde (status: 5 değer) ==='
BEGIN;
CREATE INDEX orders_status_idx ON orders (status);
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT DISTINCT status FROM orders;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
WITH RECURSIVE s AS (
    (SELECT status FROM orders ORDER BY status LIMIT 1)
  UNION ALL
    SELECT (SELECT o.status FROM orders o WHERE o.status > s.status ORDER BY o.status LIMIT 1)
    FROM s WHERE s.status IS NOT NULL
)
SELECT status FROM s WHERE status IS NOT NULL;
ROLLBACK;
