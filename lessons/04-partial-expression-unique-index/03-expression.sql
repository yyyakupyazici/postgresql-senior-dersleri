-- Ders 04 / 03 - Expression index
SET search_path = ders04;
SET max_parallel_workers_per_gather = 0;

\echo '=== A) Kolonda fonksiyon: normal index işe yaramaz'
CREATE INDEX users_email_plain ON users (email);
EXPLAIN (ANALYZE, BUFFERS) SELECT id, full_name FROM users WHERE lower(email) = 'user4711@example.com';

\echo '=== B) Expression index, ANALYZE öncesi ve sonrası'
CREATE INDEX users_email_lower ON users (lower(email));
EXPLAIN (ANALYZE, BUFFERS) SELECT id, full_name FROM users WHERE lower(email) = 'user4711@example.com';
ANALYZE users;
EXPLAIN (ANALYZE, BUFFERS) SELECT id, full_name FROM users WHERE lower(email) = 'user4711@example.com';
\echo '--- index''in KENDİ istatistiği var'
SELECT tablename, attname, n_distinct FROM pg_stats WHERE schemaname = 'ders04' AND tablename = 'users_email_lower';

\echo '=== C) İfade birebir aynı olmalı'
EXPLAIN (COSTS OFF) SELECT id FROM users WHERE lower(trim(email)) = 'user4711@example.com';
EXPLAIN (COSTS OFF) SELECT id FROM users WHERE upper(email) = 'USER4711@EXAMPLE.COM';

\echo '=== D) IMMUTABLE şartı'
\set ON_ERROR_STOP off
CREATE INDEX orders_day_bad ON orders ((created_at::date));
CREATE INDEX orders_day_bad ON orders (date_trunc('day', created_at));
\echo '--- timezone sabitlenince immutable'
CREATE INDEX orders_day_tr ON orders (((created_at AT TIME ZONE 'Europe/Istanbul')::date));
ANALYZE orders;
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(amount) FROM orders
WHERE (created_at AT TIME ZONE 'Europe/Istanbul')::date = DATE '2026-05-10';
\echo '--- alternatif: düz index + aralık'
CREATE INDEX orders_created ON orders (created_at);
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(amount) FROM orders
WHERE created_at >= timestamptz '2026-05-10 00:00 Europe/Istanbul'
  AND created_at <  timestamptz '2026-05-11 00:00 Europe/Istanbul';
SELECT relname, pg_size_pretty(pg_relation_size(oid)) AS size FROM pg_class WHERE relname IN ('orders_day_tr','orders_created') ORDER BY 1;
DROP INDEX orders_day_tr;

\echo '=== E) jsonb tek alan'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM orders WHERE payload->>'trackingNo' = 'TR0000004711';
CREATE INDEX orders_tracking ON orders ((payload->>'trackingNo'));
ANALYZE orders;
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM orders WHERE payload->>'trackingNo' = 'TR0000004711';

\echo '=== F) LIKE prefix: text_pattern_ops'
SELECT datcollate FROM pg_database WHERE datname = current_database();
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM users WHERE lower(email) LIKE 'user4711%';
CREATE INDEX users_email_lower_pat ON users (lower(email) text_pattern_ops);
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM users WHERE lower(email) LIKE 'user4711%';
\echo '--- pattern index eşitliği de karşılar, ORDER BY''ı karşılamaz'
DROP INDEX users_email_lower;
EXPLAIN (COSTS OFF) SELECT id FROM users WHERE lower(email) = 'user4711@example.com';
EXPLAIN (COSTS OFF) SELECT id FROM users ORDER BY lower(email) LIMIT 10;

\echo '=== G) Expression ve index-only scan'
VACUUM users;
EXPLAIN (ANALYZE, BUFFERS) SELECT lower(email) FROM users WHERE lower(email) = 'user4711@example.com';
CREATE INDEX users_email_lower_inc ON users (lower(email)) INCLUDE (email);
EXPLAIN (ANALYZE, BUFFERS) SELECT lower(email) FROM users WHERE lower(email) = 'user4711@example.com';
DROP INDEX users_email_lower_inc, users_email_lower_pat, users_email_plain;
