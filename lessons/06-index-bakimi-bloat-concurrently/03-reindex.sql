-- REINDEX CONCURRENTLY: önce / sonra
SET search_path = ders06, public;
\timing on
SELECT * FROM idx_stat ORDER BY index;
SELECT pg_current_wal_insert_lsn() AS lsn \gset
REINDEX INDEX CONCURRENTLY orders_pkey;
REINDEX INDEX CONCURRENTLY orders_updated_idx;
REINDEX INDEX CONCURRENTLY orders_customer_idx;
\timing off
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_insert_lsn(), :'lsn')) AS reindex_wal;
SELECT * FROM idx_stat ORDER BY index;
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM orders WHERE id BETWEEN 100000 AND 600000;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM orders WHERE id = 500000;

\echo '--- Bozulma kontrolü (amcheck)'
SELECT bt_index_check('orders_pkey', heapallindexed => true);
\echo '--- CONCURRENTLY transaction içinde çalışmaz (bilerek hata)'
BEGIN;
REINDEX INDEX CONCURRENTLY orders_pkey;
ROLLBACK;
