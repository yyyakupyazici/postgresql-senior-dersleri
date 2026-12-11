-- Ders 02 / Demo 3: "loops" ve tahmin (rows) vs gerçek (actual rows)

-- 3a) Nested Loop: iç taraf her dış satır için bir kez çalışır.
--     actual time ve rows değerleri DÖNGÜ BAŞINA ortalamadır → toplam = değer × loops
EXPLAIN (ANALYZE, BUFFERS)
SELECT c.email, o.id, o.amount
FROM customers c
JOIN orders o ON o.customer_id = c.id
WHERE c.id BETWEEN 1 AND 50;

-- 3b) Bayat istatistik: planner'ın bilmediği yeni bir değer
--     (autovacuum araya girip ANALYZE yapmasın diye sadece bu demo için kapatıyoruz)
ALTER TABLE orders SET (autovacuum_enabled = false);

UPDATE orders SET status = 'REFUNDED' WHERE id % 20 = 3;   -- 50.000 satır, istatistikte yok

EXPLAIN (ANALYZE, BUFFERS)
SELECT c.country, count(*), sum(o.amount)
FROM orders o
JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'REFUNDED'
GROUP BY c.country;

-- Planner'a gerçeği söyle
ANALYZE orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT c.country, count(*), sum(o.amount)
FROM orders o
JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'REFUNDED'
GROUP BY c.country;

-- Temizlik: veriyi geri al, autovacuum'u geri aç
UPDATE orders SET status = CASE WHEN id % 1000 = 0 THEN 'FAILED'
                                WHEN id % 50 = 1  THEN 'PENDING'
                                WHEN id % 12 = 0  THEN 'SHIPPED'
                                ELSE 'DELIVERED' END
WHERE status = 'REFUNDED';
ALTER TABLE orders RESET (autovacuum_enabled);
VACUUM ANALYZE orders;
