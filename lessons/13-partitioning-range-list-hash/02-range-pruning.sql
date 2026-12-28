-- Ders 13 — RANGE partition ve partition pruning
SET search_path = ders13;
SET timezone = 'UTC';
\pset pager off

\echo '=== P1: Mart ayının olay tipi dağılımı — partition''sız tablo'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT event_type, count(*) FROM events_plain
WHERE created_at >= '2026-03-01' AND created_at < '2026-04-01'
GROUP BY event_type;

\echo '=== P1b: Aynı sorgu — partition''lı tablo (plan-time pruning)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT event_type, count(*) FROM events
WHERE created_at >= '2026-03-01' AND created_at < '2026-04-01'
GROUP BY event_type;

\echo '=== P2: Partition key''siz sorgu: bir müşterinin bütün olayları'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM events WHERE customer_id = 4242;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM events_plain WHERE customer_id = 4242;

\echo '=== P3: Kolonda fonksiyon/cast pruning''i öldürür'
EXPLAIN (COSTS OFF)
SELECT count(*) FROM events WHERE date_trunc('month', created_at) = '2026-03-01';
EXPLAIN (COSTS OFF)
SELECT count(*) FROM events WHERE created_at::date = '2026-03-15';
\echo '--- düzeltilmiş hali: yarı açık aralık'
EXPLAIN (COSTS OFF)
SELECT count(*) FROM events WHERE created_at >= '2026-03-15' AND created_at < '2026-03-16';

\echo '=== P4: now() ile sorgu: executor başlangıcında (initial) pruning'
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT count(*) FROM events WHERE created_at >= now() - interval '7 days';

\echo '=== P5: Prepared statement + generic plan: pruning plan yerine çalışma anına kayar'
SET plan_cache_mode = force_generic_plan;
PREPARE ay_sayisi(timestamptz, timestamptz) AS
  SELECT count(*) FROM events WHERE created_at >= $1 AND created_at < $2;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE ay_sayisi('2026-06-01', '2026-06-08');
DEALLOCATE ay_sayisi;
RESET plan_cache_mode;

\echo '=== P6: Join ile çalışma-zamanı pruning: (never executed) partition''lar'
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT count(*) FROM events e
WHERE e.created_at = (SELECT max(created_at) FROM events_plain WHERE id < 1000);

\echo '=== P7: enable_partition_pruning = off ile kıyas (asla prod''da yapma)'
SET enable_partition_pruning = off;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM events WHERE created_at >= '2026-03-01' AND created_at < '2026-03-02';
RESET enable_partition_pruning;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM events WHERE created_at >= '2026-03-01' AND created_at < '2026-03-02';
