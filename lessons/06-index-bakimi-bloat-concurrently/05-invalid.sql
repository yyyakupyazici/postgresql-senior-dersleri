-- Yarım kalan CONCURRENTLY: INVALID index (04'ten kalan orders_total_idx ve orders_status_tmp de burada görünür)
SET search_path = ders06, public;
\echo '--- A) Tekillik ihlali yüzünden yarım kalan UNIQUE index (bilerek hata)'
CREATE UNIQUE INDEX CONCURRENTLY orders_customer_uq ON orders (customer_id);
\echo '--- B) statement_timeout yüzünden yarım kalan REINDEX (bilerek hata)'
SET statement_timeout = '60ms';
REINDEX INDEX CONCURRENTLY orders_updated_idx;
RESET statement_timeout;

\echo '--- C) INVALID index avı'
SELECT c.relname AS index, i.indisready AS yaziliyor, i.indisvalid AS okunuyor, pg_size_pretty(pg_relation_size(c.oid)) AS boyut
FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
WHERE NOT i.indisvalid ORDER BY 1;

\echo '--- D) IF NOT EXISTS tuzağı: "zaten var" der, geçer; index hâlâ INVALID'
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_total_idx ON orders (total);
SELECT indisready, indisvalid FROM pg_index WHERE indexrelid = 'orders_total_idx'::regclass;

\echo '--- E) indisready=t, indisvalid=f: okumada yok, yazmada var'
EXPLAIN SELECT * FROM orders WHERE total = 123.45;
SELECT pg_relation_size('orders_total_idx') AS once \gset
INSERT INTO orders (customer_id,status,total,created_at,updated_at)
SELECT g, 'NEW', g / 100.0, now(), now() FROM generate_series(1,20000) g;
SELECT pg_size_pretty(:once::bigint) AS once, pg_size_pretty(pg_relation_size('orders_total_idx')) AS yirmi_bin_insert_sonrasi;

\echo '--- F) Temizlik: INVALID olanları üret ve çalıştır'
SELECT format('DROP INDEX CONCURRENTLY %I.%I', n.nspname, c.relname) AS komut
FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE NOT i.indisvalid AND n.nspname = 'ders06'
  AND NOT EXISTS (SELECT 1 FROM pg_stat_progress_create_index p WHERE p.index_relid = i.indexrelid)  -- hâlâ kuruluyor olabilir
\gexec
SELECT count(*) AS kalan_invalid FROM pg_index WHERE NOT indisvalid;
