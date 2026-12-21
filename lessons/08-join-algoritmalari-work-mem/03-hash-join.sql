-- Ders 08 / Bölüm 2: Hash join, bucket ve batch
SET search_path = ders08, public;
SET max_parallel_workers_per_gather = 0;
SHOW hash_mem_multiplier;

\echo '=== A) Küçük taraf hash lenir. work_mem = 4MB (bütçe 4 x 2 = 8MB)'
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(c.name), sum(o.total) FROM orders o JOIN customers c ON c.id = o.customer_id;

\echo '=== B) work_mem = 32MB: tek batch, temp yok'
SET work_mem = '32MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(c.name), sum(o.total) FROM orders o JOIN customers c ON c.id = o.customer_id;

\echo '=== C) SELECT * hash tablosunu şişirir (work_mem 32MB): iki büyük tablo'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(o.id) FROM payments p JOIN orders o ON o.id = p.order_id WHERE o.created_at < '2026-03-01';
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(o) FROM payments p JOIN orders o ON o.id = p.order_id WHERE o.created_at < '2026-03-01';

\echo '=== D) Yanlış tahmin: batch sayısı çalışırken büyür (originally N)'
-- length(city) > 1 hep doğru, ama planner istatistik bulamaz ve %33 varsayar
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(c.name) FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE length(c.city) > 1;
