-- Ders 10 — Alıştırma çözümü. ÖNCE kendin dene!
-- 1) Planı auto_explain ile yakala (gerçek bir parametreyle)
LOAD 'auto_explain';
SET auto_explain.log_level = notice;
SET auto_explain.log_min_duration = '10ms';
SET auto_explain.log_analyze = on;
SET auto_explain.log_buffers = on;
SET auto_explain.log_timing = off;
PREPARE login(text) AS SELECT id, name FROM ders10.customers WHERE lower(email) = lower($1);
EXECUTE login('User4711@Example.com');

-- 2) Düzelt: expression index (Ders 04). Prod'da CONCURRENTLY.
CREATE INDEX CONCURRENTLY IF NOT EXISTS customers_lower_email_idx ON ders10.customers (lower(email));
-- Daha iyisi: yazarken normalize et (email'i küçük harfle sakla + düz UNIQUE index) ya da citext.

-- 3) Bonus: widget için covering index -> index-only scan (Ders 03)
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_created_status_idx ON ders10.orders (created_at) INCLUDE (status);
VACUUM (ANALYZE) ders10.orders;   -- visibility map güncel olsun
ANALYZE ders10.customers;          -- expression index için istatistik: rows=500 tahmini rows=1 olur

SET auto_explain.log_min_duration = 0;
EXECUTE login('User4711@Example.com');
SELECT status, count(*) FROM ders10.orders WHERE created_at > now() - interval '7 days' GROUP BY status;

-- 4) Sonra: SELECT pg_stat_statements_reset(); ./09-alistirma.sh; \i 03-pgss-analiz.sql
-- Geri al:
-- DROP INDEX CONCURRENTLY ders10.customers_lower_email_idx;
-- DROP INDEX CONCURRENTLY ders10.orders_created_status_idx;
