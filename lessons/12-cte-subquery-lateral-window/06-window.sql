-- Ders 12 — 6. Window function performansı
SET search_path = ders12;
\pset pager off

\echo '=== W1: global top-10: row_number() <= 10 vs ORDER BY ... LIMIT 10 (amount üzerinde index yok) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM (
    SELECT id, customer_id, amount, row_number() OVER (ORDER BY amount DESC) AS rn
    FROM orders
) t WHERE rn <= 10;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id, customer_id, amount FROM orders ORDER BY amount DESC LIMIT 10;

\echo '=== W2: farklı PARTITION/ORDER tanımları = ayrı Sort adımları ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT max(musteri_toplam), max(kategori_sira), max(durum_ort) FROM (
    SELECT id,
           sum(amount)  OVER (PARTITION BY customer_id)                         AS musteri_toplam,
           rank()       OVER (PARTITION BY category_id ORDER BY amount DESC)    AS kategori_sira,
           avg(amount)  OVER (PARTITION BY status)                              AS durum_ort
    FROM orders
    WHERE created_at > now() - interval '30 days'
) t;

\echo '=== W2b: window kolonları dışarıda kullanılmazsa planner onları hiç hesaplamaz ==='
EXPLAIN (COSTS OFF)
SELECT count(*) FROM (
    SELECT id, sum(amount) OVER (PARTITION BY customer_id) AS musteri_toplam
    FROM orders WHERE created_at > now() - interval '30 days'
) t;

\echo '=== W3: aynı PARTITION BY + farklı ORDER BY sırası: tek sort yetebilir ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT max(musteri_toplam), max(sira) FROM (
    SELECT id,
           sum(amount)   OVER (PARTITION BY customer_id)                      AS musteri_toplam,
           row_number()  OVER (PARTITION BY customer_id ORDER BY created_at)  AS sira
    FROM orders
    WHERE created_at > now() - interval '30 days'
) t;

\echo '=== W4: window sonucunun DIŞINDAKİ filtre: partition kolonu iner, diğeri inmez ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT * FROM (
    SELECT customer_id, id, amount,
           sum(amount) OVER (PARTITION BY customer_id) AS musteri_toplam
    FROM orders
) t
WHERE customer_id = 4242;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM (
    SELECT customer_id, id, amount,
           sum(amount) OVER (PARTITION BY customer_id) AS musteri_toplam
    FROM orders
) t
WHERE amount > 1999;

\echo '=== W5: varsayılan frame RANGE: aynı ORDER BY değerine sahip satırlar aynı toplamı alır ==='
WITH t(gun, tutar) AS (VALUES ('2026-12-01'::date, 100), ('2026-12-02', 50), ('2026-12-02', 70), ('2026-12-03', 10))
SELECT gun, tutar,
       sum(tutar) OVER (ORDER BY gun)                                          AS varsayilan_range,
       sum(tutar) OVER (ORDER BY gun ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS rows_frame
FROM t;

\echo '=== W6: lag() ile iki sipariş arası süre (tek müşteri; iki farklı frame = iki WindowAgg, tek Sort) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, created_at,
       created_at - lag(created_at) OVER w AS onceki_siparisten_beri,
       sum(amount) OVER (w ROWS UNBOUNDED PRECEDING) AS kumulatif
FROM orders
WHERE customer_id = 4242
WINDOW w AS (ORDER BY created_at DESC);
