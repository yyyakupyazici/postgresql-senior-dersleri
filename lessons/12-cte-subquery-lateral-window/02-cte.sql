-- Ders 12 — 2. CTE: inline mı, materialize mı?
SET search_path = ders12;
\pset pager off
\timing off

\echo '=== C1: tek referanslı CTE (PG12+ inline edilir) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH recent AS (
    SELECT * FROM orders WHERE created_at > now() - interval '30 days'
)
SELECT count(*) FROM recent WHERE customer_id = 4242;

\echo '=== C2: aynı CTE iki kez referanslanıyor -> otomatik MATERIALIZED (fence) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH recent AS (
    SELECT * FROM orders WHERE created_at > now() - interval '30 days'
)
SELECT (SELECT count(*) FROM recent WHERE customer_id = 4242) AS c1,
       (SELECT count(*) FROM recent WHERE customer_id = 4243) AS c2;

\echo '=== C3: NOT MATERIALIZED -> her referans ayrı ayrı inline, index kullanılır ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH recent AS NOT MATERIALIZED (
    SELECT * FROM orders WHERE created_at > now() - interval '30 days'
)
SELECT (SELECT count(*) FROM recent WHERE customer_id = 4242) AS c1,
       (SELECT count(*) FROM recent WHERE customer_id = 4243) AS c2;

\echo '=== C4: MATERIALIZED bilinçli kullanım: pahalı ara sonucu bir kez hesapla ==='
-- Bölge bazında müşteri ciroları: hem toplam hem ortalama üstü müşteri sayısı için iki kez okunuyor.
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH cust_rev AS MATERIALIZED (
    SELECT o.customer_id, sum(o.amount) AS rev
    FROM orders o
    WHERE o.created_at > now() - interval '90 days'
    GROUP BY o.customer_id
)
SELECT count(*) FILTER (WHERE rev > (SELECT avg(rev) FROM cust_rev)) AS ortalama_ustu,
       count(*) AS toplam
FROM cust_rev;

\echo '=== C5: NOT MATERIALIZED zorlarsan aynı aggregate iki kez hesaplanır ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH cust_rev AS NOT MATERIALIZED (
    SELECT o.customer_id, sum(o.amount) AS rev
    FROM orders o
    WHERE o.created_at > now() - interval '90 days'
    GROUP BY o.customer_id
)
SELECT count(*) FILTER (WHERE rev > (SELECT avg(rev) FROM cust_rev)) AS ortalama_ustu,
       count(*) AS toplam
FROM cust_rev;

\echo '=== C6: volatile fonksiyon içeren CTE inline edilmez ==='
EXPLAIN (COSTS OFF)
WITH sample AS (
    SELECT id, customer_id, random() AS r FROM orders WHERE created_at > now() - interval '1 day'
)
SELECT * FROM sample WHERE customer_id = 4242;
