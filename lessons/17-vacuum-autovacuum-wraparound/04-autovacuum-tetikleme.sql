-- Ders 17 — Bölüm 4: Autovacuum ne zaman tetiklenir, neden büyük tabloda geç kalır, nasıl yavaşlatılır
-- Not: bu demo sunucusunda autovacuum_naptime=5s (varsayılan 1min) ve log_autovacuum_min_duration=0.
\timing on
SET search_path = ders17, public;

SHOW autovacuum_vacuum_threshold;      -- 50
SHOW autovacuum_vacuum_scale_factor;   -- 0.2
SHOW autovacuum_vacuum_insert_threshold;     -- 1000 (PG13+)
SHOW autovacuum_vacuum_insert_scale_factor;  -- 0.2
SHOW autovacuum_vacuum_cost_limit;     -- -1 => vacuum_cost_limit (200)
SHOW autovacuum_vacuum_cost_delay;     -- 2ms (PG12+)

-- Her tablo için "autovacuum ne zaman gelecek?" sorgusu (per-table reloptions dahil). Bunu dashboard'a koy.
CREATE OR REPLACE VIEW public.autovacuum_durumu AS
WITH ayar AS (
  SELECT c.oid, n.nspname, c.relname, c.reltuples,
         coalesce((SELECT split_part(o, '=', 2) FROM unnest(c.reloptions) o WHERE o LIKE 'autovacuum_vacuum_threshold=%'),
                  current_setting('autovacuum_vacuum_threshold'))::float8    AS thr,
         coalesce((SELECT split_part(o, '=', 2) FROM unnest(c.reloptions) o WHERE o LIKE 'autovacuum_vacuum_scale_factor=%'),
                  current_setting('autovacuum_vacuum_scale_factor'))::float8 AS sf,
         coalesce((SELECT split_part(o, '=', 2) FROM unnest(c.reloptions) o WHERE o LIKE 'autovacuum_enabled=%'), 'true') AS enabled
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind IN ('r', 'm') AND n.nspname NOT IN ('pg_catalog', 'information_schema')
)
SELECT a.nspname || '.' || a.relname                 AS tablo,
       a.enabled,
       s.n_live_tup, s.n_dead_tup,
       round(a.thr + a.sf * greatest(a.reltuples, 0))::bigint AS esik,
       round((100.0 * s.n_dead_tup / nullif(a.thr + a.sf * greatest(a.reltuples, 0), 0))::numeric, 1) AS esigin_yuzdesi,
       s.last_autovacuum, s.autovacuum_count
FROM ayar a JOIN pg_stat_user_tables s ON s.relid = a.oid;

SELECT * FROM public.autovacuum_durumu WHERE tablo LIKE 'ders17.%';

-- Autovacuum'u varsayılan ayarlarla aç, %15 satır güncelle: eşiğin altında kalır, autovacuum GELMEZ
ALTER TABLE orders SET (autovacuum_enabled = true);
UPDATE orders SET note = 'a' WHERE id % 100 < 15 AND id <= 1000000;
SELECT pg_stat_force_next_flush();
SELECT pg_sleep(12);
SELECT tablo, n_dead_tup, esik, esigin_yuzdesi, last_autovacuum FROM public.autovacuum_durumu WHERE tablo = 'ders17.orders';

SELECT n_tup_upd, n_tup_hot_upd FROM pg_stat_user_tables WHERE relid = 'orders'::regclass;

-- Büyük/sık güncellenen tablo için per-table ayar: %1 + 1000.
-- Demo için worker'ı bilerek çok kısıyoruz (cost_limit 20, delay 10ms) ki ilerlemesini görebilelim.
ALTER TABLE orders SET (autovacuum_vacuum_scale_factor = 0.01, autovacuum_vacuum_threshold = 1000,
                        autovacuum_vacuum_cost_limit = 20, autovacuum_vacuum_cost_delay = 10);
SELECT tablo, n_dead_tup, esik, esigin_yuzdesi FROM public.autovacuum_durumu WHERE tablo = 'ders17.orders';

-- Autovacuum worker çalışırken ilerlemesini izle (throttle yüzünden birkaç saniye sürecek)
DO $$ BEGIN   -- worker başlayana kadar bekle (naptime)
  FOR i IN 1..120 LOOP
    EXIT WHEN EXISTS (SELECT 1 FROM pg_stat_progress_vacuum WHERE relid = 'ders17.orders'::regclass);
    PERFORM pg_sleep(0.25); PERFORM pg_stat_clear_snapshot();  -- DO içinde stat snapshot'ı önbelleklenir
  END LOOP;
END $$;
SELECT pg_sleep(3);
SELECT p.pid, p.phase, p.heap_blks_total, p.heap_blks_scanned, p.heap_blks_vacuumed,
       p.index_vacuum_count, p.num_dead_tuples, left(a.query, 45) AS query, a.wait_event
FROM pg_stat_progress_vacuum p JOIN pg_stat_activity a USING (pid);
SELECT pg_sleep(5);
SELECT p.pid, p.phase, p.heap_blks_total, p.heap_blks_scanned, p.heap_blks_vacuumed, a.wait_event
FROM pg_stat_progress_vacuum p JOIN pg_stat_activity a USING (pid);

-- Bitmesini bekle
DO $$ BEGIN
  FOR i IN 1..180 LOOP
    EXIT WHEN (SELECT autovacuum_count FROM pg_stat_user_tables WHERE relid = 'ders17.orders'::regclass) > 0;
    PERFORM pg_sleep(1); PERFORM pg_stat_clear_snapshot();
  END LOOP;
END $$;
SELECT tablo, n_dead_tup, last_autovacuum, autovacuum_count FROM public.autovacuum_durumu WHERE tablo = 'ders17.orders';
-- Demo ayarlarını geri al (kısma kalsın istemiyoruz)
ALTER TABLE orders RESET (autovacuum_vacuum_cost_limit, autovacuum_vacuum_cost_delay);
-- Sunucu logundaki "automatic vacuum of table ..." satırı README'de.
