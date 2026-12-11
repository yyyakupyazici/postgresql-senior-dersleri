-- Ders 02 / Demo 4: BUFFERS okumak — hit/read, dirtied/written, temp

-- 4a) work_mem yetmeyince sort diske taşar → "external merge  Disk" + temp read/written
SET max_parallel_workers_per_gather = 0;   -- tek süreçte okumak kolay olsun
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, amount FROM orders ORDER BY amount DESC, customer_id;

SET work_mem = '64MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, amount FROM orders ORDER BY amount DESC, customer_id;

-- 4b) Aynı sıralama ama LIMIT ile → top-N heapsort, bellekte birkaç KB
SET work_mem = '4MB';
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, amount FROM orders ORDER BY amount DESC, customer_id LIMIT 20;

RESET work_mem;
RESET max_parallel_workers_per_gather;

-- 4c) Hangi sorgu cache'den, hangisi diskten okudu? (shared_buffers ısınma)
--     Bu dosyayı çalıştırmadan önce sunucuyu yeniden başlatırsan ilk çalıştırmada "read" görürsün.
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM customers WHERE country = 'TR';
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM customers WHERE country = 'TR';
