-- Ders 12 — 4. Subquery: SubPlan, semi-join, anti-join ve NOT IN tuzağı
SET search_path = ders12;
\pset pager off

\echo '=== S1: SELECT listesinde correlated scalar subquery -> SubPlan, her satır için bir kez ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT c.id, c.name,
       (SELECT max(o.created_at) FROM orders o WHERE o.customer_id = c.id) AS last_order,
       (SELECT count(*)          FROM orders o WHERE o.customer_id = c.id) AS order_cnt
FROM customers c
WHERE c.region = 'ege' AND c.segment = 'kurumsal';

\echo '=== S2: aynı sorgu bütün müşterilerde (100k x 2 SubPlan) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT c.id,
       (SELECT max(o.created_at) FROM orders o WHERE o.customer_id = c.id) AS last_order,
       (SELECT count(*)          FROM orders o WHERE o.customer_id = c.id) AS order_cnt
FROM customers c;

\echo '=== S3: aynı sonuç tek GROUP BY + join ile ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT c.id, a.last_order, coalesce(a.order_cnt, 0) AS order_cnt
FROM customers c
LEFT JOIN (SELECT customer_id, max(created_at) AS last_order, count(*) AS order_cnt
           FROM orders GROUP BY customer_id) a ON a.customer_id = c.id;

\echo '=== S4: IN (subquery) ve EXISTS: ikisi de Semi Join olur ==='
EXPLAIN (COSTS OFF)
SELECT count(*) FROM customers c
WHERE c.id IN (SELECT o.customer_id FROM orders o WHERE o.amount > 1990);
EXPLAIN (COSTS OFF)
SELECT count(*) FROM customers c
WHERE EXISTS (SELECT 1 FROM orders o WHERE o.customer_id = c.id AND o.amount > 1990);

\echo '=== S5: NOT IN tuzağı: listede tek bir NULL varsa sonuç BOŞ ==='
SELECT count(*) AS not_in_null_yok FROM customers c
WHERE c.id NOT IN (SELECT customer_id FROM blocked_customers);
INSERT INTO blocked_customers VALUES (NULL, 'manuel kayit, id girilmemis');
SELECT count(*) AS not_in_tek_null_var FROM customers c
WHERE c.id NOT IN (SELECT customer_id FROM blocked_customers);
SELECT count(*) AS not_exists FROM customers c
WHERE NOT EXISTS (SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id);
DELETE FROM blocked_customers WHERE customer_id IS NULL;

\echo '=== S6: NOT IN planı: anti-join OLAMAZ, hashed SubPlan (work_mem e sığarsa) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM customers c
WHERE c.id NOT IN (SELECT customer_id FROM blocked_customers);

\echo '=== S7: NOT IN büyük listede: hash work_mem e sığmazsa düz SubPlan (O(N*M)) ==='
-- "Hiç sipariş vermemiş müşteriler": 2M satırlık listeye NOT IN
SET work_mem = '4MB';
EXPLAIN (COSTS OFF)
SELECT count(*) FROM customers c
WHERE c.id NOT IN (SELECT customer_id FROM orders);
-- Gerçek çalıştırma: 20 sn sınırı ile (bitmeyecek)
SET statement_timeout = '20s';
\timing on
SELECT count(*) FROM customers c
WHERE c.id NOT IN (SELECT customer_id FROM orders);
\timing off
RESET statement_timeout;

\echo '=== S8: aynı soru NOT EXISTS ile -> Anti Join ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM customers c
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.customer_id = c.id);
