-- Ders 08 alıştırma
SET search_path = ders08, public;
SET max_parallel_workers_per_gather = 0;
SET work_mem = '4MB';
DROP TABLE IF EXISTS shipments;
CREATE TABLE shipments (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, order_id text NOT NULL, carrier text NOT NULL);
INSERT INTO shipments (order_id, carrier)
SELECT id::text, (ARRAY['ARAS','MNG','PTT'])[1 + id % 3] FROM orders WHERE id % 2 = 0;
CREATE INDEX shipments_order_idx ON shipments (order_id);
VACUUM (ANALYZE) shipments;

EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, o.total, s.carrier
FROM orders o LEFT JOIN shipments s ON s.order_id::bigint = o.id
WHERE o.customer_id = 42;

-- ==================== ÇÖZÜM ====================
\echo '=== Hızlı düzeltme: cast i karşı tarafa al'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, o.total, s.carrier
FROM orders o LEFT JOIN shipments s ON s.order_id = o.id::text
WHERE o.customer_id = 42;

\echo '=== Kalıcı düzeltme: kolon tipini düzelt (prod da tabloyu yeniden yazar ve kilitler: Ders 20)'
ALTER TABLE shipments ALTER COLUMN order_id TYPE bigint USING order_id::bigint;
ANALYZE shipments;
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, o.total, s.carrier
FROM orders o LEFT JOIN shipments s ON s.order_id = o.id
WHERE o.customer_id = 42;
