-- Autovacuum'un HİÇ analiz etmediği yerler ve sessiz başarısızlık
SET search_path = ders07, public;

\echo '--- A) Temp tablo'
CREATE TEMP TABLE secilen AS SELECT (g * 100)::bigint AS order_id FROM generate_series(1, 5000) g;
EXPLAIN SELECT * FROM secilen WHERE order_id = 100;
ANALYZE secilen;
EXPLAIN SELECT * FROM secilen WHERE order_id = 100;

\echo '--- B) Partition''lı tablonun kendisi'
DROP TABLE IF EXISTS logs;
CREATE TABLE logs (id bigint, level text) PARTITION BY RANGE (id);
CREATE TABLE logs_1 PARTITION OF logs FOR VALUES FROM (0) TO (100000);
CREATE TABLE logs_2 PARTITION OF logs FOR VALUES FROM (100000) TO (200000);
INSERT INTO logs SELECT g, CASE WHEN g % 100 = 0 THEN 'ERROR' ELSE 'INFO' END FROM generate_series(0, 199999) g;
ANALYZE logs_1; ANALYZE logs_2;      -- autovacuum'un yapacağı en iyi şey bu
SELECT tablename, count(*) AS istatistikli_kolon FROM pg_stats WHERE schemaname = 'ders07' AND tablename LIKE 'logs%' GROUP BY 1 ORDER BY 1;
EXPLAIN SELECT level, count(*) FROM logs GROUP BY level;
ANALYZE logs;
SELECT tablename, count(*) AS istatistikli_kolon FROM pg_stats WHERE schemaname = 'ders07' AND tablename LIKE 'logs%' GROUP BY 1 ORDER BY 1;
EXPLAIN SELECT level, count(*) FROM logs GROUP BY level;

\echo '--- C) Yetkisiz kullanıcı: hata değil, WARNING'
DO $$ BEGIN CREATE ROLE ders07_app; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
GRANT USAGE ON SCHEMA ders07 TO ders07_app;
GRANT SELECT, INSERT ON orders TO ders07_app;
SET ROLE ders07_app;
ANALYZE orders;
RESET ROLE;

\echo '--- D) Bakım sorgusu: hangi tablonun istatistiği bayat?'
SELECT s.relid::regclass AS tablo, c.reltuples::bigint AS satir, s.n_mod_since_analyze AS degisen,
       round(100.0 * s.n_mod_since_analyze / greatest(c.reltuples, 1)::numeric, 1) AS yuzde,
       greatest(s.last_analyze, s.last_autoanalyze)::timestamp(0) AS son_analyze
FROM pg_stat_user_tables s JOIN pg_class c ON c.oid = s.relid
WHERE s.schemaname = 'ders07'
ORDER BY yuzde DESC NULLS LAST;
