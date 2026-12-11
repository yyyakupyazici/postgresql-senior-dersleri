-- Ders 02 / Demo 2: Aynı tablo, farklı seçicilik → farklı scan türü
-- Her sorguda: EXPLAIN (ANALYZE, BUFFERS)  →  sorgu GERÇEKTEN çalışır.

-- (a) Tek satır, PK ile → Index Scan
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM orders WHERE id = 500000;

-- (b) Bir günlük aralık (~3.456 satır). created_at fiziksel sırayla korele → Index Scan ucuz
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM orders
WHERE created_at >= '2026-03-01' AND created_at < '2026-03-02';

-- (c) Aynı aralık ama sadece index'teki kolon isteniyor → Index Only Scan (Heap Fetches'e bak)
EXPLAIN (ANALYZE, BUFFERS)
SELECT created_at FROM orders
WHERE created_at >= '2026-03-01' AND created_at < '2026-03-02';

-- (d) %2 seçicilik, satırlar tabloya dağılmış → Bitmap Index Scan + Bitmap Heap Scan
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM orders WHERE status = 'PENDING';

-- (e) %90 seçicilik → heap'e gitmek gerekiyorsa index anlamsız → Seq Scan
EXPLAIN (ANALYZE, BUFFERS) SELECT avg(amount) FROM orders WHERE status = 'DELIVERED';

-- (e2) Aynı filtre ama sadece count(*) → heap'e gitmeye gerek yok → (Parallel) Index Only Scan
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM orders WHERE status = 'DELIVERED';

-- (f) Index olmayan kolonda filtre → Seq Scan + "Rows Removed by Filter"
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM orders WHERE amount BETWEEN 100 AND 100.05;
