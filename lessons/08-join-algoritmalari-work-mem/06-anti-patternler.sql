-- Ders 08 / Bölüm 5: join anti-patternleri
SET search_path = ders08, public;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';

\echo '=== A) NOT IN: ödemesi olmayan siparişler. Sadece EXPLAIN! (4MB)'
EXPLAIN SELECT count(*) FROM orders WHERE id NOT IN (SELECT order_id FROM payments);
\echo '=== A2) NOT EXISTS'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM orders o WHERE NOT EXISTS (SELECT 1 FROM payments p WHERE p.order_id = o.id);
\echo '=== A3) NOT IN i ölçebilmek için sadece 200 sipariş'
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM orders WHERE id <= 200 AND id NOT IN (SELECT order_id FROM payments);
\echo '=== A3b) Aynı NOT IN, TÜM siparişler, work_mem = 256MB: hashed SubPlan'
BEGIN; SET LOCAL work_mem = '256MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM orders WHERE id NOT IN (SELECT order_id FROM payments);
ROLLBACK;
\echo '=== A4) NOT IN + NULL = sıfır satır'
SELECT count(*) AS not_in FROM (VALUES (1),(2),(3)) t(x) WHERE x NOT IN (SELECT y FROM (VALUES (1),(NULL::int)) s(y));
SELECT count(*) AS not_exists FROM (VALUES (1),(2),(3)) t(x) WHERE NOT EXISTS (SELECT 1 FROM (VALUES (1),(NULL::int)) s(y) WHERE y = x);

\echo '=== B) JOIN + DISTINCT yerine EXISTS'
EXPLAIN (ANALYZE, BUFFERS)
SELECT DISTINCT c.id, c.name, c.city FROM customers c JOIN orders o ON o.customer_id = c.id WHERE c.segment = 'VIP';
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.id, c.name, c.city FROM customers c WHERE c.segment = 'VIP' AND EXISTS (SELECT 1 FROM orders o WHERE o.customer_id = c.id);

\echo '=== C) Tip uyuşmazlığı: bigint = numeric index i öldürür'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM (VALUES (42::numeric), (43::numeric)) v(cid) JOIN orders o ON o.customer_id = v.cid;
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM (VALUES (42::bigint), (43::bigint)) v(cid) JOIN orders o ON o.customer_id = v.cid;

\echo '=== D) LEFT JOIN i WHERE ile bozmak (müşteri 158381 in 10 siparişi var, hiçbiri ödenmemiş)'
SELECT count(*) AS where_ile FROM orders o LEFT JOIN payments p ON p.order_id = o.id WHERE o.customer_id = 158381 AND p.amount >= 0;
SELECT count(*) AS on_ile FROM orders o LEFT JOIN payments p ON p.order_id = o.id AND p.amount >= 0 WHERE o.customer_id = 158381;
EXPLAIN SELECT o.id FROM orders o LEFT JOIN payments p ON p.order_id = o.id WHERE o.customer_id = 158381 AND p.amount >= 0;

\echo '=== E) JOIN koşulunda OR'
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM clicks k JOIN customers c ON c.id = k.customer_id OR c.id = k.id;

\echo '=== F) FK index getirmez: index siz foreign key leri bul'
BEGIN;
ALTER TABLE clicks ADD CONSTRAINT clicks_customer_fk FOREIGN KEY (customer_id) REFERENCES customers;
SELECT c.conrelid::regclass AS tablo, c.conname,
       (SELECT string_agg(a.attname, ', ' ORDER BY k.ord)
        FROM unnest(c.conkey) WITH ORDINALITY k(attnum, ord)
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.attnum) AS kolonlar
FROM pg_constraint c
WHERE c.contype = 'f'
  AND NOT EXISTS (SELECT 1 FROM pg_index i
                  WHERE i.indrelid = c.conrelid AND i.indisvalid AND i.indpred IS NULL
                    AND (i.indkey::int2[])[0:cardinality(c.conkey) - 1] @> c.conkey);
ROLLBACK;
