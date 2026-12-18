-- default_statistics_target ve n_distinct
SET search_path = ders07, public;
SET max_parallel_workers_per_gather = 0;

\echo '--- A) Orta boy "balina" müşteriler: target 100 bunları kaçırabilir'
CREATE TABLE IF NOT EXISTS events (tenant_id int NOT NULL, payload int NOT NULL) WITH (autovacuum_enabled = off);
TRUNCATE events;
-- 300 orta boy tenant (her biri 2.000 satır) + 200.000 küçük tenant (her biri 2 satır)
INSERT INTO events SELECT 1 + g % 300, g FROM generate_series(1, 600000) g;
INSERT INTO events SELECT 1000 + g % 200000, g FROM generate_series(1, 400000) g;
\timing on
SET default_statistics_target = 100;
ANALYZE events;
\timing off
SELECT n_distinct, cardinality(most_common_vals) AS mcv FROM pg_stats WHERE schemaname='ders07' AND tablename='events' AND attname='tenant_id';
-- MCV listesine girmeyen orta boy tenant'lar için tahmin
SELECT t AS mcv_disi_tenant FROM generate_series(1,300) t
WHERE NOT t = ANY (SELECT unnest(most_common_vals::text::int[]) FROM pg_stats WHERE schemaname='ders07' AND tablename='events' AND attname='tenant_id')
ORDER BY t LIMIT 1 \gset
SELECT count(*) AS mcv_disinda_kalan_orta_boy FROM generate_series(1,300) t
WHERE NOT t = ANY (SELECT unnest(most_common_vals::text::int[]) FROM pg_stats WHERE schemaname='ders07' AND tablename='events' AND attname='tenant_id');
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM events WHERE tenant_id = :mcv_disi_tenant;

ALTER TABLE events ALTER COLUMN tenant_id SET STATISTICS 500;
\timing on
ANALYZE events;
\timing off
SELECT n_distinct, cardinality(most_common_vals) AS mcv FROM pg_stats WHERE schemaname='ders07' AND tablename='events' AND attname='tenant_id';
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM events WHERE tenant_id = :mcv_disi_tenant;

\echo '--- B) n_distinct: target artırmak bile yetmeyebilir'
SELECT count(DISTINCT tenant_id) AS gercek_farkli FROM events;
EXPLAIN (ANALYZE, TIMING OFF) SELECT tenant_id, count(*) FROM events GROUP BY tenant_id;
\echo '    elle n_distinct = -0.2 (satır sayısının %20si)'
ALTER TABLE events ALTER COLUMN tenant_id SET (n_distinct = -0.2);
EXPLAIN SELECT tenant_id, count(*) FROM events GROUP BY tenant_id;   -- ANALYZE'a kadar etkisiz
ANALYZE events;
EXPLAIN (ANALYZE, TIMING OFF) SELECT tenant_id, count(*) FROM events GROUP BY tenant_id;

\echo '--- C) Yüksek targetın bedeli: ANALYZE süresi ve planlama'
SET default_statistics_target = 100;
\timing on
ANALYZE orders;
SET default_statistics_target = 1000;
ANALYZE orders;
\timing off
EXPLAIN (SUMMARY) SELECT * FROM orders a JOIN orders b ON a.customer_id = b.customer_id WHERE a.city = 'city050';
SET default_statistics_target = 100;
ANALYZE orders;
EXPLAIN (SUMMARY) SELECT * FROM orders a JOIN orders b ON a.customer_id = b.customer_id WHERE a.city = 'city050';
