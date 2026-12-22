-- Ders 09 alıştırma: "Mart ayının yeni siparişleri" admin ekranı, 201. sayfa
SET search_path = ders09, public;
SET max_parallel_workers_per_gather = 0;

-- SORU: Bu sorgu neden yavaş? Kaç anti-pattern sayabilirsin?
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM orders
WHERE to_char(created_at, 'YYYY-MM') = '2026-03'
  AND coalesce(status, '') = 'NEW'
ORDER BY created_at DESC
LIMIT 20 OFFSET 4000;

-- ================= ÇÖZÜM =================
-- 1) Aralık + çıplak kolon, 2) gereksiz coalesce yok, 3) sadece gereken kolonlar,
-- 4) benzersiz sıralama (id tie-breaker), 5) OFFSET yerine keyset.
-- Önce bir imleç bulalım (gerçekte bir önceki sayfanın son satırından gelir):
SELECT created_at, id FROM orders
WHERE created_at >= '2026-03-01 00:00+03' AND created_at < '2026-04-01 00:00+03' AND status = 'NEW'
ORDER BY created_at DESC, id DESC OFFSET 3999 LIMIT 1 \gset cur_

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, customer_id, status, total, created_at FROM orders
WHERE created_at >= '2026-03-01 00:00+03' AND created_at < '2026-04-01 00:00+03'
  AND status = 'NEW'
  AND (created_at, id) < (:'cur_created_at', :cur_id)
ORDER BY created_at DESC, id DESC
LIMIT 20;

-- Bonus: "durum + zaman" ekranı sık kullanılıyorsa sıralamayla uyumlu partial index
CREATE INDEX orders_new_created_idx ON orders (created_at DESC, id DESC) WHERE status = 'NEW';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, customer_id, status, total, created_at FROM orders
WHERE created_at >= '2026-03-01 00:00+03' AND created_at < '2026-04-01 00:00+03'
  AND status = 'NEW'
  AND (created_at, id) < (:'cur_created_at', :cur_id)
ORDER BY created_at DESC, id DESC
LIMIT 20;
DROP INDEX orders_new_created_idx;
