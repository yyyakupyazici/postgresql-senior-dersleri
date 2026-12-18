-- Gece yüklemesi bitti, mutabakat hemen çalıştı. ANALYZE henüz yok.
SET search_path = ders07, public;
SET max_parallel_workers_per_gather = 0;    -- planlar kısa ve karşılaştırılabilir olsun

DROP TABLE IF EXISTS payments, bank_lines;
CREATE TABLE payments   (import_id int NOT NULL, ref text NOT NULL, amount numeric(12,2) NOT NULL) WITH (autovacuum_enabled = off);
CREATE TABLE bank_lines (import_id int NOT NULL, ref text NOT NULL, amount numeric(12,2) NOT NULL) WITH (autovacuum_enabled = off);
-- 30 eski yükleme, her biri 10.000 satır
INSERT INTO payments   SELECT 1 + (g - 1) / 10000, 'R' || g, g % 1000 FROM generate_series(1, 300000) g;
INSERT INTO bank_lines SELECT import_id, ref, amount FROM payments;
CREATE INDEX payments_import_idx   ON payments (import_id);
CREATE INDEX bank_lines_import_idx ON bank_lines (import_id);
SELECT pg_stat_force_next_flush();     -- INSERT sayaçları ANALYZE'dan önce yazılsın
VACUUM ANALYZE payments;
VACUUM ANALYZE bank_lines;

-- Bu gecenin yüklemesi: 31
INSERT INTO payments   SELECT 31, 'R' || g, g % 1000 FROM generate_series(300001, 310000) g;
INSERT INTO bank_lines SELECT import_id, ref, amount FROM payments WHERE import_id = 31;
SELECT pg_stat_force_next_flush();

\echo '--- A) ANALYZE ÖNCESİ'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM payments p JOIN bank_lines b ON b.ref = p.ref AND b.import_id = p.import_id
WHERE p.import_id = 31 AND p.amount = b.amount;

\echo '--- B) Autovacuum bunu ne zaman fark ederdi? (varsayılan eşik)'
SELECT s.relname, s.n_mod_since_analyze AS degisen,
       (current_setting('autovacuum_analyze_threshold')::int
        + current_setting('autovacuum_analyze_scale_factor')::float * c.reltuples)::bigint AS esik
FROM pg_stat_user_tables s JOIN pg_class c ON c.oid = s.relid
WHERE s.schemaname = 'ders07' AND s.relname IN ('payments', 'bank_lines') ORDER BY 1;

\timing on
ANALYZE payments, bank_lines;
\timing off

\echo '--- C) ANALYZE SONRASI'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM payments p JOIN bank_lines b ON b.ref = p.ref AND b.import_id = p.import_id
WHERE p.import_id = 31 AND p.amount = b.amount;

\echo '--- D) ANALYZE transaction içinde: veriyle birlikte commit, veriyle birlikte rollback'
BEGIN;
INSERT INTO payments SELECT 32, 'R' || g, g % 1000 FROM generate_series(310001, 320000) g;
EXPLAIN SELECT * FROM payments WHERE import_id = 32;
ANALYZE payments;
EXPLAIN SELECT * FROM payments WHERE import_id = 32;
SELECT mode FROM pg_locks WHERE relation = 'payments'::regclass AND mode = 'ShareUpdateExclusiveLock';
ROLLBACK;
EXPLAIN SELECT * FROM payments WHERE import_id = 32;

\echo '--- E) Dürüst karşı örnek: yanlış tahmin her zaman yavaş değil'
INSERT INTO orders (customer_id, country, city, status, import_id, email, total, created_at)
SELECT 2 + g % 100000, 'C01', 'city010', 'NEW', 21, 'New' || g || '@Example.com', 10,
       timestamptz '2026-06-24 00:00+03' + g * interval '1 second'
FROM generate_series(1, 50000) g;
INSERT INTO order_items SELECT o.id, l, 1 + l, 1 FROM orders o, generate_series(1, 3) l WHERE o.import_id = 21;
EXPLAIN (ANALYZE, BUFFERS)
SELECT sum(i.qty) FROM orders o JOIN order_items i ON i.order_id = o.id WHERE o.import_id = 21;
ANALYZE orders, order_items;
EXPLAIN (ANALYZE, BUFFERS)
SELECT sum(i.qty) FROM orders o JOIN order_items i ON i.order_id = o.id WHERE o.import_id = 21;
