-- Ders 11 — Alıştırma: "Ege'nin en iyi müşterileri" ekranı yavaş ve yanlış
SET search_path = ders11;
SET max_parallel_workers_per_gather = 0;

-- Bir ekip "son 30 günün en iyi 100 müşterisi" için şu view'ı yazmış:
CREATE OR REPLACE VIEW v_top_customers_30d AS
SELECT c.id, c.name, c.region, sum(o.amount) AS revenue_30d
FROM orders o
JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'PAID' AND o.created_at >= timestamptz '2026-11-24 00:00+03'
GROUP BY c.id, c.name, c.region
ORDER BY revenue_30d DESC
LIMIT 100;

-- Bölge ekranı da bunu kullanıyor (saniyede ~20 istek):
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM v_top_customers_30d WHERE region = 'Ege';

-- Görevler:
-- 1) Bölge ekranı neden 100 değil ~10 satır dönüyor? Neden her çağrıda ~160 bin sipariş işleniyor?
-- 2) Doğru sonucu (her bölgenin kendi ilk 100'ü) veren bir tanım yaz.
-- 3) Bunu, dashboard okumalarını bloklamadan 5 dakikada bir tazelenebilecek bir matview'a çevir.
--    Gerekli index'leri ekle, bölge sorgusunun önce/sonra planını karşılaştır.
-- 4) Refresh'in son ne zaman başarılı olduğunu nereden bileceksin?
