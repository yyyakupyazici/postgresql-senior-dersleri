-- Ders 07 alıştırma: kurulum + çözüm
SET search_path = ders07, public;
SET max_parallel_workers_per_gather = 0;
DROP TABLE IF EXISTS devices;
CREATE TABLE devices (id bigint PRIMARY KEY, vendor text NOT NULL, model text NOT NULL, attrs jsonb NOT NULL);
INSERT INTO devices
SELECT g, 'V' || (g % 50), 'V' || (g % 50) || '-M' || (g / 50 % 4),
       jsonb_build_object('region', CASE WHEN g % 10 = 0 THEN 'DE' ELSE 'TR' END, 'fw', g % 7)
FROM generate_series(1, 300000) g;
ANALYZE devices;

\echo '--- Önce'
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM devices WHERE vendor = 'V7' AND model = 'V7-M2';
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM devices WHERE attrs->>'region' = 'TR';
EXPLAIN (ANALYZE, TIMING OFF) SELECT vendor, model, count(*) FROM devices GROUP BY vendor, model;

-- ÇÖZÜM (önce kendin dene) ------------------------------------------------------
CREATE STATISTICS devices_vendor_model_st (ndistinct, dependencies, mcv) ON vendor, model FROM devices;
CREATE STATISTICS devices_region_st ON (attrs->>'region') FROM devices;
ANALYZE devices;

\echo '--- Tuzak: 200 çift var ama varsayılan hedef 100. MCV listesine kim girerse... 8 kez ANALYZE et, tahmine bak'
CREATE OR REPLACE FUNCTION tahmin(sorgu text) RETURNS numeric LANGUAGE plpgsql AS $$
DECLARE j json;
BEGIN
  EXECUTE 'EXPLAIN (FORMAT JSON) ' || sorgu INTO j;
  RETURN (j->0->'Plan'->>'Plan Rows')::numeric;
END $$;
CREATE OR REPLACE FUNCTION tekrarla(n int) RETURNS numeric[] LANGUAGE plpgsql AS $$
DECLARE r numeric[] := '{}';
BEGIN
  FOR i IN 1..n LOOP
    ANALYZE devices;
    r := r || tahmin($q$SELECT * FROM ders07.devices WHERE vendor = 'V7' AND model = 'V7-M2'$q$);
  END LOOP;
  RETURN r;
END $$;
SELECT tekrarla(8) AS hedef_100;
ALTER STATISTICS devices_vendor_model_st SET STATISTICS 300;
SELECT tekrarla(8) AS hedef_300;

\echo '--- Sonra'
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM devices WHERE vendor = 'V7' AND model = 'V7-M2';
EXPLAIN (ANALYZE, TIMING OFF) SELECT * FROM devices WHERE attrs->>'region' = 'TR';
EXPLAIN (ANALYZE, TIMING OFF) SELECT vendor, model, count(*) FROM devices GROUP BY vendor, model;
