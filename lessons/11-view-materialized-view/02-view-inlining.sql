-- Ders 11 — 2. View inlining: view bir "kayıtlı sorgu"dur, planner onu açar
SET search_path = ders11;
SET max_parallel_workers_per_gather = 0;

-- A) Basit join view'ı: dıştaki WHERE base tabloya kadar iner
CREATE OR REPLACE VIEW v_order_details AS
SELECT o.id, o.customer_id, o.status, o.amount, o.created_at,
       c.name AS customer_name, c.region, c.segment
FROM orders o
LEFT JOIN customers c ON c.id = o.customer_id;

\echo '--- A1: view üzerinden müşteri filtresi'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM v_order_details WHERE customer_id = 4242;

-- A2) Join removal: sadece orders kolonlarını istersen LEFT JOIN customers hiç çalışmaz
\echo '--- A2: join removal (sadece orders kolonları)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id, amount FROM v_order_details WHERE customer_id = 4242;

-- A3) Aynı view INNER JOIN ile yazılsaydı: join kaldırılamaz
CREATE OR REPLACE VIEW v_order_details_inner AS
SELECT o.id, o.customer_id, o.status, o.amount, o.created_at,
       c.name AS customer_name, c.region, c.segment
FROM orders o
JOIN customers c ON c.id = o.customer_id;

\echo '--- A3: INNER JOIN view, sadece orders kolonları'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id, amount FROM v_order_details_inner WHERE customer_id = 4242;

-- B) GROUP BY view'ı: gruplama kolonuna filtre iner, aggregate sonucuna filtre inmez
CREATE OR REPLACE VIEW v_customer_totals AS
SELECT customer_id, count(*) AS order_count, sum(amount) AS total_amount, max(created_at) AS last_order_at
FROM orders
WHERE status <> 'CANCELLED'
GROUP BY customer_id;

\echo '--- B1: gruplama kolonuna filtre (iner)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM v_customer_totals WHERE customer_id = 4242;

\echo '--- B2: aggregate sonucuna filtre (inemez: önce 100.000 grup hesaplanır)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM v_customer_totals WHERE total_amount > 75000;

-- C) Window function view'ı: PARTITION BY kolonuna filtre iner, diğerlerine inmez
CREATE OR REPLACE VIEW v_orders_ranked AS
SELECT o.*, row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC) AS rn
FROM orders o;

\echo '--- C1: partition kolonuna filtre (iner)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id, created_at, rn FROM v_orders_ranked WHERE customer_id = 4242 AND rn <= 3;

\echo '--- C2: başka kolona filtre (inemez: 2M satırın tamamı sıralanır)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id, created_at, rn FROM v_orders_ranked WHERE created_at >= '2026-12-23 23:00+03' AND rn = 1;

-- D) LIMIT içeren view: filtre view'ın içine giremez (anlamı değişirdi)
CREATE OR REPLACE VIEW v_latest_orders AS
SELECT * FROM orders ORDER BY created_at DESC LIMIT 1000;

\echo '--- D: LIMIT içeren view + dış filtre'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM v_latest_orders WHERE customer_id = 4242;
