-- Bloat nasıl oluşur, nasıl ölçülür, VACUUM neyi yapar / yapmaz
SET search_path = ders06, public;

CREATE OR REPLACE VIEW idx_stat AS
SELECT c.relname AS index, pg_size_pretty(pg_relation_size(c.oid)) AS boyut,
       s.leaf_pages, s.empty_pages AS bos, s.deleted_pages AS silinmis,
       s.avg_leaf_density AS doluluk, s.leaf_fragmentation AS parcalanma
FROM pg_class c JOIN pg_index i ON i.indexrelid = c.oid
JOIN pg_am am ON am.oid = c.relam AND am.amname = 'btree',
LATERAL pgstatindex(c.oid) s
WHERE c.relnamespace = 'ders06'::regnamespace AND i.indrelid = 'orders'::regclass;

\echo '--- 1) taze'
SELECT * FROM idx_stat ORDER BY index;

\echo '--- 2) 4 tur: her turda satırların farklı %20si güncelleniyor, ardından VACUUM'
SELECT setseed(0.42);
UPDATE orders SET updated_at = timestamptz '2026-06-23 00:00+03' + random() * interval '1 day' WHERE id % 5 = 0;
VACUUM orders;
UPDATE orders SET updated_at = timestamptz '2026-06-24 00:00+03' + random() * interval '1 day' WHERE id % 5 = 1;
VACUUM orders;
UPDATE orders SET updated_at = timestamptz '2026-06-25 00:00+03' + random() * interval '1 day' WHERE id % 5 = 2;
VACUUM orders;
UPDATE orders SET updated_at = timestamptz '2026-06-26 00:00+03' + random() * interval '1 day' WHERE id % 5 = 3;
VACUUM orders;
SELECT * FROM idx_stat ORDER BY index;

\echo '--- 3) toplu silme: eski siparişlerin %90ı (her 10 satırdan 9u) gidiyor'
DELETE FROM orders WHERE id <= 800000 AND id % 10 <> 0;
\echo 'DELETE sonrası, VACUUM öncesi'
SELECT * FROM idx_stat ORDER BY index;
VACUUM (VERBOSE) orders;
\echo 'VACUUM sonrası: boyut KÜÇÜLMEZ'
SELECT * FROM idx_stat ORDER BY index;
ANALYZE orders;
SELECT count(*) AS kalan_satir, pg_size_pretty(pg_relation_size('orders')) AS heap FROM orders;

\echo '--- 4) bloat sorguya ne yapar? (aynı iki sorgu, REINDEX öncesi)'
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM orders WHERE id BETWEEN 100000 AND 600000;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM orders WHERE id = 500000;
