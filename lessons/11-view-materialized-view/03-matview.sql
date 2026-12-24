-- Ders 11 — 3. Materialized view: sonucu diske yaz, okumayı ucuzlat, tazeliği yönet
SET search_path = ders11;
SET max_parallel_workers_per_gather = 0;
\timing on

-- Dashboard sorgusu: son 30 günün bölge bazında günlük satışları
CREATE OR REPLACE VIEW v_daily_sales AS
SELECT (o.created_at AT TIME ZONE 'Europe/Istanbul')::date AS day,
       c.region,
       count(*)      AS order_count,
       sum(o.amount) AS revenue
FROM orders o
JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'PAID'
GROUP BY 1, 2;

\echo '--- A: dashboard sorgusu normal view üzerinden'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT day, sum(revenue) FROM v_daily_sales
WHERE day >= date '2026-11-24' GROUP BY day ORDER BY day;

-- Aynı tanımı materialize et
DROP MATERIALIZED VIEW IF EXISTS mv_daily_sales;
\echo '--- B: CREATE MATERIALIZED VIEW'
CREATE MATERIALIZED VIEW mv_daily_sales AS SELECT * FROM v_daily_sales;
CREATE INDEX mv_daily_sales_day_idx ON mv_daily_sales (day);
ANALYZE mv_daily_sales;
SELECT count(*) AS mv_satir, pg_size_pretty(pg_total_relation_size('mv_daily_sales')) AS mv_boyut FROM mv_daily_sales;

\echo '--- C: aynı dashboard sorgusu matview üzerinden'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT day, sum(revenue) FROM mv_daily_sales
WHERE day >= date '2026-11-24' GROUP BY day ORDER BY day;

\echo '--- D: CONCURRENTLY unique index olmadan'
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_daily_sales;

CREATE UNIQUE INDEX mv_daily_sales_uq ON mv_daily_sales (day, region);

-- Refresh maliyetini daha büyük bir matview'da ölçelim: müşteri başına toplamlar (100.000 satır)
DROP MATERIALIZED VIEW IF EXISTS mv_customer_totals;
CREATE MATERIALIZED VIEW mv_customer_totals AS SELECT * FROM v_customer_totals;
CREATE UNIQUE INDEX mv_customer_totals_uq ON mv_customer_totals (customer_id);
ANALYZE mv_customer_totals;
SELECT pg_size_pretty(pg_total_relation_size('mv_customer_totals')) AS mv_customer_totals_boyut;

\echo '--- E1: 1.000 yeni sipariş + REFRESH (normal)'
INSERT INTO orders
SELECT 2000000 + g, 1 + (g * 37) % 100000, 'PAID', 100, timestamptz '2026-12-24 12:00+03' + g * interval '1 second'
FROM generate_series(1, 1000) g;
SELECT pg_relation_filenode('mv_customer_totals') AS fn0, pg_current_wal_lsn() AS lsn0 \gset
REFRESH MATERIALIZED VIEW mv_customer_totals;
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'lsn0')) AS wal,
       :'fn0' AS filenode_once, pg_relation_filenode('mv_customer_totals') AS filenode_sonra;

\echo '--- E2: 1.000 yeni sipariş daha + REFRESH CONCURRENTLY'
INSERT INTO orders
SELECT 2001000 + g, 1 + (g * 41) % 100000, 'PAID', 100, timestamptz '2026-12-24 13:00+03' + g * interval '1 second'
FROM generate_series(1, 1000) g;
SELECT pg_stat_force_next_flush();
SELECT n_tup_ins AS ins0, n_tup_del AS del0 FROM pg_stat_user_tables WHERE relname = 'mv_customer_totals' \gset
SELECT pg_relation_filenode('mv_customer_totals') AS fn1, pg_current_wal_lsn() AS lsn1 \gset
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_customer_totals;
SELECT pg_stat_force_next_flush();
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'lsn1')) AS wal,
       :'fn1' AS filenode_once, pg_relation_filenode('mv_customer_totals') AS filenode_sonra;
SELECT n_tup_ins - :ins0 AS eklenen, n_tup_del - :del0 AS silinen, n_dead_tup
FROM pg_stat_user_tables WHERE relname = 'mv_customer_totals';

\echo '--- E3: her satırı değiştiren bir değişiklik (PAID siparişlere +1 TL): önce CONCURRENTLY'
-- VACUUM: refresh süresine "yeni güncellenmiş 1,6M satırı ilk okuma" (hint bit, pruning) maliyeti karışmasın
UPDATE orders SET amount = amount + 1 WHERE status = 'PAID';
VACUUM orders;
SELECT pg_stat_force_next_flush();
SELECT n_tup_ins AS ins2, n_tup_del AS del2 FROM pg_stat_user_tables WHERE relname = 'mv_customer_totals' \gset
SELECT pg_current_wal_lsn() AS lsn2 \gset
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_customer_totals;
SELECT pg_stat_force_next_flush();
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'lsn2')) AS wal,
       pg_size_pretty(pg_total_relation_size('mv_customer_totals')) AS boyut,
       n_tup_ins - :ins2 AS eklenen, n_tup_del - :del2 AS silinen, n_dead_tup
FROM pg_stat_user_tables WHERE relname = 'mv_customer_totals';

\echo '--- E4: aynı büyüklükte değişiklik (geri al): bu kez normal REFRESH'
UPDATE orders SET amount = amount - 1 WHERE status = 'PAID';
VACUUM orders;
SELECT pg_current_wal_lsn() AS lsn3 \gset
REFRESH MATERIALIZED VIEW mv_customer_totals;
SELECT pg_stat_force_next_flush();
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'lsn3')) AS wal,
       pg_size_pretty(pg_total_relation_size('mv_customer_totals')) AS boyut, n_dead_tup
FROM pg_stat_user_tables WHERE relname = 'mv_customer_totals';
VACUUM (ANALYZE) orders;

\echo '--- G: matview ne zaman tazelendi? PostgreSQL bunu TUTMAZ'
SELECT schemaname, matviewname, ispopulated FROM pg_matviews WHERE schemaname = 'ders11';
\timing off
