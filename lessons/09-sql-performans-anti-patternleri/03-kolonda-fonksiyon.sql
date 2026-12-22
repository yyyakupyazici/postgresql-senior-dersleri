-- Ders 09 / Bölüm 2: Kolona fonksiyon uygulamak (sargable olmayan koşullar)
SET search_path = ders09, public;
SET max_parallel_workers_per_gather = 0;
SET TimeZone = 'Europe/Istanbul';

-- A) Bir günün siparişleri: kolonu dönüştürmek
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE created_at::date = date '2026-03-01';

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE date_trunc('day', created_at) = timestamptz '2026-03-01';

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE extract(month FROM created_at) = 3 AND extract(year FROM created_at) = 2026;

-- Doğrusu: kolonu çıplak bırak, sabiti dönüştür. Yarı açık aralık [başlangıç, bitiş)
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders
WHERE created_at >= date '2026-03-01' AND created_at < date '2026-03-01' + 1;

-- B) "O zaman expression index açarım": timestamptz -> date oturum saat dilimine bağlı, IMMUTABLE değil
CREATE INDEX orders_day_idx ON orders ((created_at::date));      -- HATA verir
-- Saat dilimini sabitlersen olur, ama sorgunun da TAM bu ifadeyi yazması gerekir:
CREATE INDEX orders_day_ist_idx ON orders (((created_at AT TIME ZONE 'Europe/Istanbul')::date));
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE (created_at AT TIME ZONE 'Europe/Istanbul')::date = date '2026-03-01';
DROP INDEX orders_day_ist_idx;     -- ekstra index = ekstra yazma maliyeti; aralık sorgusu zaten yetiyordu

-- C) lower(email): unique index var ama kullanılamıyor
DROP INDEX IF EXISTS customers_email_lower_uq;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM customers WHERE lower(email) = 'musteri4242@ornek.com';
-- Çözüm (Ders 04): veriyi normalize et ya da ifade index'i
CREATE UNIQUE INDEX customers_email_lower_uq ON customers (lower(email));
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM customers WHERE lower(email) = 'musteri4242@ornek.com';
DROP INDEX customers_email_lower_uq;   -- script tekrar çalışabilsin

-- D) Kolon üzerinde aritmetik ve COALESCE
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM orders WHERE id + 0 = 500000;                          -- index kullanılamaz
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM orders WHERE created_at + interval '7 days' > now() - interval '180 days';   -- sabite taşı
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM orders WHERE created_at > now() - interval '180 days' - interval '7 days';  -- aynı anlam, sargable
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE coalesce(status, 'DONE') = 'FAILED';   -- NOT NULL kolonda gereksiz coalesce
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE status = 'FAILED';                     -- partial index devreye girer

-- E) Tip dönüşümü (Ders 08'den hatırlatma): parametre kolondan farklı tipteyse dönüşüm kolona uygulanır
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM orders WHERE id::text = '500000';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM orders WHERE id = '500000';          -- tipsiz literal kolonun tipine çevrilir
