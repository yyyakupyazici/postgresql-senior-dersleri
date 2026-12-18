-- Bağımlı kolonlar: planner olasılıkları çarpar
SET search_path = ders07, public;
SET max_parallel_workers_per_gather = 0;

DROP STATISTICS IF EXISTS orders_geo_dep, orders_geo_st, orders_month_st, orders_email_st;
CREATE INDEX IF NOT EXISTS orders_city_idx    ON orders (city);
CREATE INDEX IF NOT EXISTS orders_created_idx ON orders (created_at);
ANALYZE orders;

\echo '--- A) Önce'
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM orders WHERE country = 'C05' AND city = 'city050';
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM orders WHERE country = 'C05' AND city = 'city120';   -- imkânsız çift
EXPLAIN (ANALYZE, TIMING OFF) SELECT country, city, count(*) FROM orders GROUP BY country, city;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM orders WHERE country = 'C05' AND city = 'city120' ORDER BY created_at LIMIT 10;

\echo '--- B) Sadece dependencies'
CREATE STATISTICS orders_geo_dep (dependencies) ON country, city FROM orders;
EXPLAIN SELECT * FROM orders WHERE country = 'C05' AND city = 'city050';  -- ANALYZE'a kadar etkisiz
ANALYZE orders;
EXPLAIN SELECT * FROM orders WHERE country = 'C05' AND city = 'city050';
EXPLAIN SELECT * FROM orders WHERE country = 'C05' AND city = 'city120';
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM orders WHERE country = 'C05' AND city = 'city120' ORDER BY created_at LIMIT 10;
SELECT dependencies FROM pg_stats_ext WHERE statistics_name = 'orders_geo_dep';

\echo '--- C) ndistinct + mcv'
DROP STATISTICS orders_geo_dep;
CREATE STATISTICS orders_geo_st (ndistinct, dependencies, mcv) ON country, city FROM orders;
ALTER STATISTICS orders_geo_st SET STATISTICS 300;    -- 200 çiftin hepsi MCV listesine sığsın
ANALYZE orders;
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM orders WHERE country = 'C05' AND city = 'city050';
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM orders WHERE country = 'C05' AND city = 'city120';
EXPLAIN (ANALYZE, TIMING OFF) SELECT country, city, count(*) FROM orders GROUP BY country, city;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM orders WHERE country = 'C05' AND city = 'city120' ORDER BY created_at LIMIT 10;
SELECT n_distinct, cardinality(most_common_freqs) AS mcv FROM pg_stats_ext WHERE statistics_name = 'orders_geo_st';

\echo '--- D) Expression istatistiği: index kurmadan'
EXPLAIN (ANALYZE, TIMING OFF) SELECT date_trunc('month', created_at, 'UTC'), count(*) FROM orders GROUP BY 1;
CREATE STATISTICS orders_month_st ON (date_trunc('month', created_at, 'UTC')) FROM orders;
CREATE STATISTICS orders_email_st ON (lower(email)) FROM orders;
ANALYZE orders;
EXPLAIN (ANALYZE, TIMING OFF) SELECT date_trunc('month', created_at, 'UTC'), count(*) FROM orders GROUP BY 1;
EXPLAIN SELECT * FROM orders WHERE lower(email) = 'user42@example.com';

\echo '--- E) İstatistiğin ÇÖZEMEDİĞİ: filtre ile sıralama arasındaki ilişki'
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM orders WHERE status = 'NEW' ORDER BY created_at LIMIT 10;
CREATE INDEX orders_new_created_idx ON orders (created_at) WHERE status = 'NEW';
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT id FROM orders WHERE status = 'NEW' ORDER BY created_at LIMIT 10;
DROP INDEX orders_new_created_idx;
