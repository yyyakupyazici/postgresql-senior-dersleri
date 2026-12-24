-- Ders 11 — Alıştırma çözümü (önce kendin dene)
SET search_path = ders11;
SET max_parallel_workers_per_gather = 0;

-- 2) Bölge başına ilk 100: window function, LIMIT yok
DROP MATERIALIZED VIEW IF EXISTS mv_top_customers_30d;
CREATE MATERIALIZED VIEW mv_top_customers_30d AS
SELECT id, name, region, revenue_30d, rank_in_region
FROM (
    SELECT c.id, c.name, c.region, sum(o.amount) AS revenue_30d,
           row_number() OVER (PARTITION BY c.region ORDER BY sum(o.amount) DESC, c.id) AS rank_in_region
    FROM orders o
    JOIN customers c ON c.id = o.customer_id
    WHERE o.status = 'PAID' AND o.created_at >= timestamptz '2026-11-24 00:00+03'
    GROUP BY c.id, c.name, c.region
) t
WHERE rank_in_region <= 100;

-- 3) CONCURRENTLY için unique index (WHERE'siz, düz kolon) + ekranın sorgusu için index
CREATE UNIQUE INDEX mv_top_customers_30d_uq ON mv_top_customers_30d (id);
CREATE INDEX mv_top_customers_30d_region_idx ON mv_top_customers_30d (region, rank_in_region);
ANALYZE mv_top_customers_30d;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM mv_top_customers_30d WHERE region = 'Ege' ORDER BY rank_in_region;

SELECT region, count(*) FROM mv_top_customers_30d GROUP BY region ORDER BY region;

\timing on
CALL refresh_matview('mv_top_customers_30d');   -- 05'teki prosedür: advisory lock + log
\timing off

-- 4) Tazelik
SELECT matview, max(finished_at) AS son_refresh, now() - max(finished_at) AS yas
FROM matview_refresh_log WHERE matview = 'mv_top_customers_30d'::regclass GROUP BY matview;
