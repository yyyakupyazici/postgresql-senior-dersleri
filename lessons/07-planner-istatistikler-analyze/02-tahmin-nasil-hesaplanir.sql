-- Planner'ın rows tahminini pg_stats'tan elle hesaplıyoruz
SET search_path = ders07, public;

\echo '--- A) Planner ne biliyor?'
SELECT attname, n_distinct, null_frac, cardinality(most_common_freqs) AS mcv_sayisi,
       cardinality(histogram_bounds) AS histogram, round(correlation::numeric, 2) AS corr
FROM pg_stats WHERE schemaname = 'ders07' AND tablename = 'orders' ORDER BY attname;

\echo '--- B) MCV: değer -> oran'
SELECT v AS status, f AS oran, round(f * (SELECT reltuples FROM pg_class WHERE oid = 'orders'::regclass)) AS tahmin
FROM pg_stats s, unnest(s.most_common_vals::text::text[], s.most_common_freqs) u(v, f)
WHERE schemaname = 'ders07' AND tablename = 'orders' AND attname = 'status';
EXPLAIN SELECT * FROM orders WHERE status = 'CANCELLED';

\echo '--- C) MCV dışındaki değer: kalan oran / kalan farklı değer sayısı'
SELECT round(((1 - (SELECT sum(f) FROM unnest(most_common_freqs) f))
        / ((CASE WHEN n_distinct < 0 THEN -n_distinct * c.reltuples ELSE n_distinct END)
           - cardinality(most_common_freqs)) * c.reltuples)::numeric, 1) AS elle_hesap
FROM pg_stats s JOIN pg_class c ON c.oid = 'orders'::regclass
WHERE s.schemaname = 'ders07' AND s.tablename = 'orders' AND s.attname = 'customer_id';
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM orders WHERE customer_id = 4243;
EXPLAIN SELECT * FROM orders WHERE customer_id = 1;

\echo '--- D) Aralık: histogram'
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM orders WHERE created_at >= '2026-06-01 00:00+03' AND created_at < '2026-06-08 00:00+03';

\echo '--- E) Planner hiçbir şey bilmiyorsa: sabit varsayımlar'
EXPLAIN SELECT * FROM orders WHERE lower(email) = 'user42@example.com';   -- %0,5
EXPLAIN SELECT * FROM orders WHERE total * 2 > 500;                       -- %33
