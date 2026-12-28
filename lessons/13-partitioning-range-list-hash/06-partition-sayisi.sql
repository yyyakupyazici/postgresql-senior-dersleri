-- Ders 13 — Çok fazla partition: planlama süresi ve lock sayısı
-- 1.095 günlük partition (3 yıl) vs 36 aylık partition, aynı 1M satır
SET search_path = ders13;
SET timezone = 'UTC';
\pset pager off

DROP TABLE IF EXISTS metrics_daily, metrics_monthly;
CREATE TABLE metrics_daily   (device_id int NOT NULL, ts timestamptz NOT NULL, val float8) PARTITION BY RANGE (ts);
CREATE TABLE metrics_monthly (device_id int NOT NULL, ts timestamptz NOT NULL, val float8) PARTITION BY RANGE (ts);
DO $$
DECLARE d date;
BEGIN
  FOR d IN SELECT generate_series(date '2024-01-01', date '2026-12-30', interval '1 day')::date LOOP
    EXECUTE format('CREATE TABLE ders13.%I PARTITION OF ders13.metrics_daily FOR VALUES FROM (%L) TO (%L)',
                   'metrics_d_' || to_char(d, 'YYYYMMDD'), d || ' 00:00+00', (d + 1) || ' 00:00+00');
  END LOOP;
  FOR d IN SELECT generate_series(date '2024-01-01', date '2026-12-01', interval '1 month')::date LOOP
    EXECUTE format('CREATE TABLE ders13.%I PARTITION OF ders13.metrics_monthly FOR VALUES FROM (%L) TO (%L)',
                   'metrics_m_' || to_char(d, 'YYYYMM'), d || ' 00:00+00', (d + interval '1 month')::date || ' 00:00+00');
  END LOOP;
END $$;
INSERT INTO metrics_daily
SELECT g % 500, timestamptz '2024-01-01 00:00+00' + (g * 94.6) * interval '1 second', random()
FROM generate_series(0, 999999) g;
INSERT INTO metrics_monthly SELECT * FROM metrics_daily;
CREATE INDEX ON metrics_daily (device_id, ts);
CREATE INDEX ON metrics_monthly (device_id, ts);
ANALYZE metrics_daily, metrics_monthly;

SELECT 'daily' AS tablo, count(*) AS partition FROM pg_inherits WHERE inhparent = 'metrics_daily'::regclass
UNION ALL
SELECT 'monthly', count(*) FROM pg_inherits WHERE inhparent = 'metrics_monthly'::regclass;

\echo '=== N1: Partition key''li sorgu (tek güne pruning): planlama süresi'
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF) SELECT avg(val) FROM metrics_daily   WHERE device_id = 7 AND ts >= '2026-06-01' AND ts < '2026-06-02';
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF) SELECT avg(val) FROM metrics_monthly WHERE device_id = 7 AND ts >= '2026-06-01' AND ts < '2026-06-02';

\echo '=== N2: Partition key''siz sorgu ve generic plan: süreleri bir yardımcı fonksiyonla ölçelim'
DROP FUNCTION IF EXISTS ders13.plan_ozet(text);
CREATE FUNCTION ders13.plan_ozet(q text)
RETURNS TABLE (planning_ms numeric, execution_ms numeric) LANGUAGE plpgsql AS $$
DECLARE j json;
BEGIN
  EXECUTE 'EXPLAIN (ANALYZE, FORMAT JSON) ' || q INTO j;
  planning_ms  := round((j->0->>'Planning Time')::numeric, 2);
  execution_ms := round((j->0->>'Execution Time')::numeric, 2);
  RETURN NEXT;
END $$;

SELECT * FROM plan_ozet($q$SELECT max(ts) FROM ders13.metrics_daily WHERE device_id = 7$q$) \g /dev/null
SELECT 'daily  / key''siz max(ts)' AS senaryo, * FROM plan_ozet($q$SELECT max(ts) FROM ders13.metrics_daily   WHERE device_id = 7$q$)
UNION ALL
SELECT 'monthly/ key''siz max(ts)', * FROM plan_ozet($q$SELECT max(ts) FROM ders13.metrics_monthly WHERE device_id = 7$q$)
UNION ALL
SELECT 'daily  / tek gün', * FROM plan_ozet($q$SELECT avg(val) FROM ders13.metrics_daily WHERE device_id = 7 AND ts >= '2026-06-01' AND ts < '2026-06-02'$q$)
UNION ALL
SELECT 'monthly/ tek gün', * FROM plan_ozet($q$SELECT avg(val) FROM ders13.metrics_monthly WHERE device_id = 7 AND ts >= '2026-06-01' AND ts < '2026-06-02'$q$);

\echo '=== N3: Key''siz sorgu kaç lock alıyor? (her partition + her index = 1 lock)'
BEGIN;
SELECT max(ts) FROM metrics_daily WHERE device_id = 7;
SELECT count(*) AS toplam_lock, count(*) FILTER (WHERE fastpath) AS fastpath, count(*) FILTER (WHERE NOT fastpath) AS ana_lock_tablosu
FROM pg_locks WHERE pid = pg_backend_pid() AND locktype = 'relation';
COMMIT;
BEGIN;
SELECT avg(val) FROM metrics_daily WHERE device_id = 7 AND ts >= '2026-06-01' AND ts < '2026-06-02';
SELECT count(*) AS toplam_lock, count(*) FILTER (WHERE fastpath) AS fastpath, count(*) FILTER (WHERE NOT fastpath) AS ana_lock_tablosu
FROM pg_locks WHERE pid = pg_backend_pid() AND locktype = 'relation';
COMMIT;
SHOW max_locks_per_transaction;

\echo '=== N4: Generic plan (prepared statement) + çok partition: plan-time pruning yok, plan 1.095 partition''lık'
SET plan_cache_mode = force_generic_plan;
PREPARE gunluk(int, timestamptz, timestamptz) AS
  SELECT avg(val) FROM metrics_daily WHERE device_id = $1 AND ts >= $2 AND ts < $3;
\timing on
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE gunluk(7, '2026-06-01', '2026-06-02');
EXECUTE gunluk(7, '2026-06-01', '2026-06-02');
EXECUTE gunluk(7, '2026-06-01', '2026-06-02');
\timing off
SET plan_cache_mode = force_custom_plan;
\timing on
EXECUTE gunluk(7, '2026-06-01', '2026-06-02');
EXECUTE gunluk(7, '2026-06-01', '2026-06-02');
\timing off
DEALLOCATE gunluk;
RESET plan_cache_mode;
