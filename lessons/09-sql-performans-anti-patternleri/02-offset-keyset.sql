-- Ders 09 / Bölüm 1: OFFSET vs keyset pagination
SET search_path = ders09, public;
SET max_parallel_workers_per_gather = 0;   -- planlar sade kalsın

-- A) "Son siparişler" ekranı, sayfa başına 20 satır. Sayfa 1, 501, 50.001
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, customer_id, status, total, created_at
FROM orders ORDER BY created_at DESC, id DESC
LIMIT 20 OFFSET 0;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, customer_id, status, total, created_at
FROM orders ORDER BY created_at DESC, id DESC
LIMIT 20 OFFSET 10000;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, customer_id, status, total, created_at
FROM orders ORDER BY created_at DESC, id DESC
LIMIT 20 OFFSET 1000000 - 20;

-- B) Keyset (seek): bir önceki sayfanın SON satırını hatırla, oradan devam et.
--    Son sayfanın son satırını bul (gerçek uygulamada istemci bu imleci taşır):
SELECT created_at, id FROM orders ORDER BY created_at DESC, id DESC OFFSET 1000000 - 21 LIMIT 1 \gset last_

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, customer_id, status, total, created_at
FROM orders
WHERE (created_at, id) < (:'last_created_at', :last_id)      -- satır karşılaştırması: tek index aralığı
ORDER BY created_at DESC, id DESC
LIMIT 20;

-- C) Yanlış keyset 1: sadece created_at ile. Eşit zamanlı satırlar ATLANIR.
SELECT created_at, id FROM orders ORDER BY created_at DESC, id DESC LIMIT 2;   -- 1. sayfa = 2 satır olsun
-- imleç sadece created_at: 2. satırın "ikizi" (aynı saniye) 2. sayfaya hiç gelmez
SELECT created_at, id FROM orders
WHERE created_at < (SELECT created_at FROM orders ORDER BY created_at DESC, id DESC OFFSET 1 LIMIT 1)
ORDER BY created_at DESC, id DESC LIMIT 2;

-- D) Yanlış keyset 2: satır karşılaştırması yerine AND/OR'la açık yazım. Sonuç doğru ama plana bak.
--    Ortadaki bir sayfanın imleci (500.000 satır geride):
SELECT created_at, id FROM orders ORDER BY created_at DESC, id DESC OFFSET 499999 LIMIT 1 \gset mid_
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, created_at FROM orders
WHERE (created_at, id) < (:'mid_created_at', :mid_id)
ORDER BY created_at DESC, id DESC
LIMIT 20;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id, created_at FROM orders
WHERE created_at < :'mid_created_at' OR (created_at = :'mid_created_at' AND id < :mid_id)
ORDER BY created_at DESC, id DESC
LIMIT 20;

-- E) OFFSET ve kayan veri: kullanıcı 1. sayfadayken yeni sipariş gelir, 2. sayfada aynı satırı tekrar görür.
BEGIN;
SELECT id FROM orders ORDER BY created_at DESC, id DESC LIMIT 5 OFFSET 0;     -- sayfa 1
INSERT INTO orders (customer_id, status, total, created_at, details)
VALUES (1, 'NEW', 10, now() + interval '1 year', 'yeni');                     -- araya giren kayıt
SELECT id FROM orders ORDER BY created_at DESC, id DESC LIMIT 5 OFFSET 5;     -- sayfa 2: ilk id tekrar!
ROLLBACK;

-- F) "Toplam sayfa sayısı" için count(*): her istekte tüm tabloyu sayar
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT count(*) FROM orders;
-- Yaklaşık sayı yeterliyse:
SELECT reltuples::bigint AS yaklasik_satir FROM pg_class WHERE oid = 'ders09.orders'::regclass;
