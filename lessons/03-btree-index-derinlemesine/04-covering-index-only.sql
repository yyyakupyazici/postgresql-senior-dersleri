-- Ders 03 / Bölüm 3: Covering index (INCLUDE), index-only scan ve visibility map
SET search_path = ders03;
SET max_parallel_workers_per_gather = 0;

-- "Müşteri sipariş geçmişi" ekranı: customer_id ile gelir, 3 kolon gösterir
CREATE INDEX orders_customer ON orders (customer_id);

-- A) Düz index: her eşleşen satır için heap'e gidilir
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT created_at, status, amount FROM orders WHERE customer_id = 4711;

-- B) Covering index: gösterilen kolonlar INCLUDE ile leaf'e konur
CREATE INDEX orders_customer_cov ON orders (customer_id) INCLUDE (created_at, status, amount);
DROP INDEX orders_customer;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT created_at, status, amount FROM orders WHERE customer_id = 4711;

-- Büyük resim: 2000 müşterinin geçmişini topluca okumak
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT sum(amount) FROM orders WHERE customer_id BETWEEN 1000 AND 2999;

-- C) SELECT * index-only scan'i öldürür (note kolonu index'te yok)
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM orders WHERE customer_id = 4711;

-- D) Visibility map: index-only scan'in gizli bağımlılığı
SELECT * FROM pg_visibility_map_summary('orders');

-- Tablonun sadece ~%2.7'sine dağınık UPDATE (gerçek hayatta: durum güncellemeleri)
UPDATE orders SET status = 'SHIPPED' WHERE id % 37 = 0;

SELECT * FROM pg_visibility_map_summary('orders');

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT sum(amount) FROM orders WHERE customer_id BETWEEN 1000 AND 2999;

VACUUM orders;
SELECT * FROM pg_visibility_map_summary('orders');

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT sum(amount) FROM orders WHERE customer_id BETWEEN 1000 AND 2999;

-- E) INCLUDE mı, key kolon mu?
CREATE INDEX orders_customer_keys ON orders (customer_id, created_at, status, amount);

SELECT indexrelid::regclass AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_index
WHERE indrelid = 'orders'::regclass
  AND indexrelid::regclass::text IN ('orders_customer_cov', 'orders_customer_keys');

-- Fark boyutta değil, yetenekte: key kolonlar sıralı, INCLUDE kolonlar değil
EXPLAIN (COSTS OFF)
SELECT created_at, amount FROM orders WHERE customer_id = 4711 ORDER BY created_at DESC LIMIT 3;

DROP INDEX orders_customer_keys;
EXPLAIN (COSTS OFF)
SELECT created_at, amount FROM orders WHERE customer_id = 4711 ORDER BY created_at DESC LIMIT 3;

-- F) UNIQUE + INCLUDE: tekillik sadece key kolonlarda kontrol edilir
CREATE UNIQUE INDEX orders_id_cov ON orders (id) INCLUDE (tenant_id);
EXPLAIN (COSTS OFF) SELECT tenant_id FROM orders WHERE id = 123;
DROP INDEX orders_id_cov;
