-- Ders 17 — Bölüm 2: UPDATE/DELETE dead tuple üretir, VACUUM ne yapar, ne yapmaz
\timing on
SET search_path = ders17, public;

-- Başlangıç: tuple seviyesinde resim
SELECT table_len / 1024 / 1024 AS mb, tuple_count, dead_tuple_count,
       round(dead_tuple_percent::numeric, 1) AS dead_pct, round(free_percent::numeric, 1) AS free_pct
FROM pgstattuple('orders');

-- Satırların %30'unu güncelle (MVCC: her UPDATE yeni bir tuple versiyonu yazar, eskisi dead olur)
UPDATE orders SET status = 'DONE', updated_at = now() WHERE id % 10 < 3;
-- %10'unu sil
DELETE FROM orders WHERE id % 10 = 9;
SELECT pg_stat_force_next_flush();  -- istatistikleri hemen yaz (normalde ~1 sn gecikme olur)

SELECT n_live_tup, n_dead_tup, n_tup_upd, n_tup_hot_upd, n_tup_del, last_vacuum, last_autovacuum
FROM pg_stat_user_tables WHERE relid = 'orders'::regclass;

SELECT table_len / 1024 / 1024 AS mb, tuple_count, dead_tuple_count,
       round(dead_tuple_percent::numeric, 1) AS dead_pct, round(free_percent::numeric, 1) AS free_pct
FROM pgstattuple('orders');

-- Dead tuple'lar okumayı da yavaşlatır: seq scan dead versiyonları da okur
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF) SELECT count(*) FROM orders;

-- VACUUM (VERBOSE): çıktıyı satır satır okuyacağız
VACUUM (VERBOSE) orders;

SELECT table_len / 1024 / 1024 AS mb, tuple_count, dead_tuple_count,
       round(dead_tuple_percent::numeric, 1) AS dead_pct, round(free_percent::numeric, 1) AS free_pct
FROM pgstattuple('orders');
SELECT n_live_tup, n_dead_tup, last_vacuum, vacuum_count FROM pg_stat_user_tables WHERE relid = 'orders'::regclass;

-- Boyut küçülmedi! Boşluk FSM'e yazıldı, yeni INSERT/UPDATE'ler tekrar kullanacak:
SELECT count(*) AS bos_yeri_olan_page, pg_size_pretty(sum(avail)) AS toplam_bos
FROM pg_freespace('orders') WHERE avail > 0;

SELECT pg_size_pretty(pg_table_size('orders')) AS insert_oncesi_boyut;
INSERT INTO orders
SELECT 2000000 + g, (random() * 50000)::int, 'NEW', 10, now(), repeat('y', 40)
FROM generate_series(1, 100000) g;
SELECT pg_size_pretty(pg_table_size('orders')) AS insert_sonrasi_boyut;  -- büyümedi: FSM'deki boşluk kullanıldı

-- VACUUM FULL: tabloyu baştan yazar, diske geri verir. Ama ACCESS EXCLUSIVE kilit alır (SELECT bile bekler).
SELECT pg_size_pretty(pg_total_relation_size('orders')) AS full_oncesi_toplam;
VACUUM (FULL, VERBOSE) orders;
SELECT pg_size_pretty(pg_total_relation_size('orders')) AS full_sonrasi_toplam;
