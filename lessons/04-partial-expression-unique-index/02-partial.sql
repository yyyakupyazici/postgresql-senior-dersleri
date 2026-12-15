-- Ders 04 / 02 - Partial index
SET search_path = ders04;
SET max_parallel_workers_per_gather = 0;

\echo '=== A) Index yok: iş kuyruğu sorgusu'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, amount FROM orders WHERE status = 'PENDING' ORDER BY created_at LIMIT 20;

\echo '=== B) Full index vs partial index'
CREATE INDEX orders_status_created_full ON orders (status, created_at);
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, amount FROM orders WHERE status = 'PENDING' ORDER BY created_at LIMIT 20;

CREATE INDEX orders_pending_created ON orders (created_at) WHERE status = 'PENDING';
SELECT relname, relpages, reltuples::bigint AS girdi, pg_size_pretty(pg_relation_size(oid)) AS size
FROM pg_class WHERE relname IN ('orders_status_created_full', 'orders_pending_created') ORDER BY 1;

DROP INDEX orders_status_created_full;
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, amount FROM orders WHERE status = 'PENDING' ORDER BY created_at LIMIT 20;

\echo '=== C) Implication: sorgunun WHERE''i predicate''i mantıken içermeli'
CREATE INDEX orders_coupon ON orders (coupon_code) WHERE coupon_code IS NOT NULL;
CREATE INDEX orders_big ON orders (customer_id) WHERE amount > 400;
ANALYZE orders;
\echo '--- coupon_code = X, IS NOT NULL''i ispatlar'
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE coupon_code = 'KUPON105';
\echo '--- amount > 450, amount > 400''ü ispatlar'
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE customer_id = 42 AND amount > 450;
\echo '--- amount > 300 ispatlamaz'
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE customer_id = 42 AND amount > 300;
\echo '--- IN (PENDING, FAILED) ispatlamaz'
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE status IN ('PENDING','FAILED') ORDER BY created_at LIMIT 20;
\echo '--- anlamca aynı ama farklı yazılmış ifade ispatlamaz'
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE upper(status) = 'PENDING' ORDER BY created_at LIMIT 20;

\echo '=== D) Prepared statement: custom plan vs generic plan'
PREPARE q(text) AS SELECT id, amount FROM orders WHERE status = $1 ORDER BY created_at LIMIT 20;
SET plan_cache_mode = auto;
EXECUTE q('PENDING') \g /dev/null
EXECUTE q('PENDING') \g /dev/null
EXECUTE q('PENDING') \g /dev/null
EXECUTE q('PENDING') \g /dev/null
EXECUTE q('PENDING') \g /dev/null
EXECUTE q('PENDING') \g /dev/null
EXECUTE q('PENDING') \g /dev/null
SELECT name, generic_plans, custom_plans FROM pg_prepared_statements WHERE name = 'q';
EXPLAIN (ANALYZE, BUFFERS) EXECUTE q('PENDING');
SET plan_cache_mode = force_generic_plan;
EXPLAIN (ANALYZE, BUFFERS) EXECUTE q('PENDING');
RESET plan_cache_mode;
DEALLOCATE q;

\echo '=== E) Predicate kolonu HOT''u etkiler'
CREATE TABLE job (id int PRIMARY KEY, status text NOT NULL, run_at timestamptz NOT NULL, attempts int NOT NULL DEFAULT 0)
    WITH (fillfactor = 50, autovacuum_enabled = off);
INSERT INTO job SELECT g, 'DONE', now(), 0 FROM generate_series(1, 20000) g;
CREATE INDEX job_pending ON job (run_at) WHERE status = 'PENDING';
UPDATE job SET attempts = attempts + 1 WHERE id % 10 = 0;       -- index'le ilgisiz kolon
SELECT pg_stat_force_next_flush();
SELECT n_tup_upd, n_tup_hot_upd FROM pg_stat_user_tables WHERE relid = 'job'::regclass;
UPDATE job SET status = 'ARCHIVED' WHERE id % 10 = 5;           -- satır index'e HİÇ girmiyor, ama kolon predicate'te
SELECT pg_stat_force_next_flush();
SELECT n_tup_upd, n_tup_hot_upd FROM pg_stat_user_tables WHERE relid = 'job'::regclass;
SELECT pg_relation_size('job_pending') AS job_pending_bytes, (SELECT reltuples FROM pg_class WHERE relname='job_pending') AS girdi;

\echo '=== F) Yazma maliyeti: 100.000 DELIVERED insert, full vs partial index'
CREATE TABLE w_full (LIKE orders);
CREATE INDEX ON w_full (status, created_at);
CREATE TABLE w_part (LIKE orders);
CREATE INDEX ON w_part (created_at) WHERE status = 'PENDING';
CHECKPOINT;
SELECT pg_current_wal_insert_lsn() AS a \gset
INSERT INTO w_full SELECT * FROM orders WHERE id <= 100000;
SELECT pg_current_wal_insert_lsn() AS b \gset
INSERT INTO w_part SELECT * FROM orders WHERE id <= 100000;
SELECT pg_current_wal_insert_lsn() AS c \gset
SELECT pg_size_pretty(pg_wal_lsn_diff(:'b', :'a')) AS wal_full_index,
       pg_size_pretty(pg_wal_lsn_diff(:'c', :'b')) AS wal_partial_index;
DROP TABLE w_full, w_part;
