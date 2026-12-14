-- Ders 03 / Bölüm 2: Composite index'te kolon sırası
SET search_path = ders03;
SET max_parallel_workers_per_gather = 0;  -- planları sade görmek için (sadece bu oturum)

-- Uygulamanın en sık sorgusu: "Bu kiracının Haziran siparişleri, en yeniden eskiye, ilk 20"
-- (tenant_id = eşitlik, created_at = aralık + sıralama)

-- A) "Range kolonu önde" index'i
CREATE INDEX orders_created_tenant ON orders (created_at, tenant_id);

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, created_at, amount
FROM orders
WHERE tenant_id = 42
  AND created_at >= '2026-06-01' AND created_at < '2026-07-01'
ORDER BY created_at DESC
LIMIT 20;

-- Aynı index, ama tüm Haziran (LIMIT yok): kaç sayfa okunuyor?
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*)
FROM orders
WHERE tenant_id = 42
  AND created_at >= '2026-06-01' AND created_at < '2026-07-01';

DROP INDEX orders_created_tenant;

-- B) Kural: önce EŞİTLİK kolonları, sonra ARALIK/SIRALAMA kolonu
CREATE INDEX orders_tenant_created ON orders (tenant_id, created_at);

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, created_at, amount
FROM orders
WHERE tenant_id = 42
  AND created_at >= '2026-06-01' AND created_at < '2026-07-01'
ORDER BY created_at DESC
LIMIT 20;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*)
FROM orders
WHERE tenant_id = 42
  AND created_at >= '2026-06-01' AND created_at < '2026-07-01';

-- C) Leftmost prefix: baştaki kolon sorguda yoksa? (PG16; PG18'de skip scan var, aşağıda anlatılıyor)
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*)
FROM orders
WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';

-- D) IN listesi: her değer için index'e ayrı iniş, ama sıralama artık bedava değil
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, created_at
FROM orders
WHERE tenant_id IN (42, 43, 44)
ORDER BY created_at DESC
LIMIT 20;

-- E) Karışık sıralama yönü: ORDER BY tenant_id, created_at DESC
EXPLAIN (COSTS OFF)
SELECT id FROM orders ORDER BY tenant_id, created_at DESC LIMIT 20;

CREATE INDEX orders_tenant_created_desc ON orders (tenant_id, created_at DESC);
EXPLAIN (COSTS OFF)
SELECT id FROM orders ORDER BY tenant_id, created_at DESC LIMIT 20;
DROP INDEX orders_tenant_created_desc;
-- orders_tenant_created kalıyor (sonraki bölümlerde kullanılacak)
