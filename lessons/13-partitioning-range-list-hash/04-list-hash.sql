-- Ders 13 — LIST ve HASH partition, DEFAULT partition, satır yönlendirme
SET search_path = ders13;
SET timezone = 'UTC';
\pset pager off

\echo '=== L1: LIST pruning'
EXPLAIN (COSTS OFF) SELECT count(*) FROM orders_by_region WHERE region = 'ege';
EXPLAIN (COSTS OFF) SELECT count(*) FROM orders_by_region WHERE region IN ('ege', 'dogu');

\echo '=== L2: DEFAULT partition tuzağı: içinde karadeniz satırları varken karadeniz partition''ı açmak'
SELECT tableoid::regclass AS partition, region, count(*)
FROM orders_by_region GROUP BY 1, 2 ORDER BY 1, 2;
\set ON_ERROR_STOP 0
CREATE TABLE orders_by_region_karadeniz PARTITION OF orders_by_region FOR VALUES IN ('karadeniz');
\set ON_ERROR_STOP 1
\echo '--- Boş bir değer için partition açmak bile DEFAULT''u baştan sona tarar (ve ACCESS EXCLUSIVE lock altında):'
SELECT seq_scan AS def_seq_scan_once FROM pg_stat_user_tables WHERE relname = 'orders_by_region_def';
\timing on
CREATE TABLE orders_by_region_yeni PARTITION OF orders_by_region FOR VALUES IN ('kktc');
\timing off
SELECT pg_stat_force_next_flush();
SELECT seq_scan AS def_seq_scan_sonra FROM pg_stat_user_tables WHERE relname = 'orders_by_region_def';
DROP TABLE orders_by_region_yeni;

\echo '=== L3: HASH partition: dağılım ve pruning'
SELECT tableoid::regclass AS partition, count(*) FROM carts GROUP BY 1 ORDER BY 1;
EXPLAIN (COSTS OFF) SELECT * FROM carts WHERE customer_id = 4242;
EXPLAIN (COSTS OFF) SELECT count(*) FROM carts WHERE customer_id IN (1, 2, 3);
EXPLAIN (COSTS OFF) SELECT count(*) FROM carts WHERE customer_id BETWEEN 1 AND 10;

\echo '=== L4: Hiçbir partition''a uymayan satır'
\set ON_ERROR_STOP 0
INSERT INTO events VALUES (99999999, '2027-03-05 10:00+00', 1, 'ege', 'login', 'x');
\set ON_ERROR_STOP 1

\echo '=== L5: Partition key''i UPDATE etmek = satır başka partition''a taşınır (DELETE + INSERT)'
BEGIN;
SELECT tableoid::regclass, ctid, created_at FROM events WHERE id = 1000000;
UPDATE events SET created_at = created_at + interval '45 days' WHERE id = 1000000;
SELECT tableoid::regclass, ctid, created_at FROM events WHERE id = 1000000;
ROLLBACK;

\echo '=== L6: Her partition ayrı bir tablo: istatistik, vacuum, boyut partition başına'
SELECT relname, n_live_tup, n_dead_tup, last_autovacuum, last_analyze IS NOT NULL AS analyzed
FROM pg_stat_user_tables WHERE schemaname = 'ders13' AND relname LIKE 'events_2026_0%' ORDER BY relname LIMIT 4;
SELECT * FROM pg_partition_tree('events') LIMIT 5;
