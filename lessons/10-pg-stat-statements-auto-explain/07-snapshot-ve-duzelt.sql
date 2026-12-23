-- Ders 10 — Snapshot al, düzelt, aynı yükü tekrar koş, queryid üzerinden karşılaştır.
-- Sıra: (1) bu dosyanın "SNAPSHOT" bölümü  (2) düzeltmeler  (3) reset + ./02-workload.sh  (4) 08-karsilastir.sql
-- Not: pg_stat_statements kümülatiftir. Prod'da reset yerine periyodik snapshot + fark (delta) kullanılır.

-- ===== SNAPSHOT =====
DROP TABLE IF EXISTS ders10.pgss_once;
CREATE TABLE ders10.pgss_once AS
SELECT now() AS alindi, queryid, query, calls, total_exec_time, mean_exec_time,
       shared_blks_hit + shared_blks_read AS sayfa, temp_blks_written
FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database());

-- ===== DÜZELTMELER =====
-- 1) customer_orders: unutulmuş FK index'i. Sıralamayı da karşılasın (Ders 03).
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_customer_created_idx
    ON ders10.orders (customer_id, created_at DESC);
-- 2) top_customers_report: diske taşma. Sadece bu raporu çalıştıran rol için work_mem artır
--    (global değil!). Demoda pgbench aynı rolle bağlandığı için veritabanı+rol düzeyinde:
ALTER ROLE postgres IN DATABASE dersler SET work_mem = '64MB';

SELECT pg_stat_statements_reset();
\echo 'Şimdi: ./02-workload.sh çalıştır, sonra 08-karsilastir.sql çalıştır.'
