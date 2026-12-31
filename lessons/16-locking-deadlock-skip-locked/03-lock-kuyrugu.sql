-- Ders 16 / 03: Lock kuyruğu — "ADD COLUMN 1 ms sürer" diyip prod'u durdurmak
-- psql -h localhost -U postgres -d dersler -f 03-lock-kuyrugu.sql
SET search_path = ders16, public;
\pset null '∅'
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=rapor_b');
SELECT dblink_connect('c', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=migration_c');
SELECT dblink_connect('d', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=api_d');
SELECT dblink_connect('e', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=api_e');

\echo ===== 2.1 B: transaction açık unutulmuş bir okuma (idle in transaction) =====
SELECT dblink_exec('b', 'BEGIN');
SELECT * FROM dblink('b', 'SELECT count(*) FROM ders16.orders WHERE customer_id = 42') AS t(n bigint);

\echo ===== 2.2 C: migration "ALTER TABLE orders ADD COLUMN note text" (lock_timeout YOK) =====
SELECT dblink_send_query('c', 'ALTER TABLE ders16.orders ADD COLUMN note text');
SELECT pg_sleep(0.2);
\echo ===== 2.3 D ve E: sıradan API sorguları, tek satır okuyor =====
SELECT dblink_send_query('d', 'SELECT amount FROM ders16.orders WHERE id = 5');
SELECT dblink_send_query('e', 'INSERT INTO ders16.orders VALUES (900001, 7, 10, now())');
SELECT pg_sleep(0.5);

\echo ===== 2.4 Blocking ağacı =====
-- Prod'da elinin altında olması gereken sorgu: kim, kimi, ne kadar süredir bekletiyor?
SELECT a.pid,
       a.application_name                       AS app,
       a.state,
       a.wait_event_type || ':' || a.wait_event AS bekleme,
       pg_blocking_pids(a.pid)                  AS engelleyen,
       round(extract(epoch FROM now() - a.xact_start)::numeric, 1) AS tx_sn,
       left(a.query, 55)                        AS sorgu
FROM pg_stat_activity a
WHERE a.application_name IN ('rapor_b', 'migration_c', 'api_d', 'api_e')
ORDER BY a.xact_start;

SELECT a.application_name AS app, l.relation::regclass AS tablo, l.mode, l.granted
FROM pg_locks l JOIN pg_stat_activity a USING (pid)
WHERE l.relation = 'ders16.orders'::regclass
ORDER BY l.granted DESC, a.query_start;

\echo ===== 2.5 Kurtarma: migrationi iptal et, kuyruk hemen boşalır =====
SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE application_name = 'migration_c';
SELECT * FROM dblink_get_result('c', false) AS t(sonuc text);   -- hata: canceling statement
SELECT * FROM dblink_get_result('c') AS t(sonuc text);
SELECT * FROM dblink_get_result('d') AS t(amount numeric);
SELECT * FROM dblink_get_result('d') AS t(amount numeric);
SELECT * FROM dblink_get_result('e') AS t(sonuc text);
SELECT * FROM dblink_get_result('e') AS t(sonuc text);

\echo ===== 2.6 Doğrusu: lock_timeout ile migration =====
\timing on
SELECT dblink_exec('c', 'SET lock_timeout = ''2s''');
SELECT dblink_exec('c', 'ALTER TABLE ders16.orders ADD COLUMN note text');  -- 2 sn sonra 55P03
\timing off
-- lock_timeout'lu deneme sırasında API sorguları en fazla 2 sn bekler, sonsuza kadar değil.

\echo ===== 2.7 Tekrar deneyen migration (DO + EXCEPTION, her deneme kendi subtransactioninda) =====
-- Rapor oturumu B 1.2 sn sonra bitecek (arka planda); migration bu arada denemeye devam ediyor.
SELECT dblink_send_query('b', 'SELECT pg_sleep(1.2); COMMIT');
DO $$
DECLARE deneme int := 0;
BEGIN
  SET LOCAL lock_timeout = '500ms';
  LOOP
    deneme := deneme + 1;
    BEGIN
      ALTER TABLE ders16.orders ADD COLUMN IF NOT EXISTS note text;
      RAISE NOTICE 'ALTER % . denemede başarılı', deneme;
      EXIT;
    EXCEPTION WHEN lock_not_available THEN
      RAISE NOTICE 'deneme % : kilit alınamadı, tekrar', deneme;
      PERFORM pg_sleep(0.2 * deneme);
      IF deneme >= 5 THEN RAISE; END IF;
    END;
  END LOOP;
END $$;

SELECT * FROM dblink_get_result('b') AS t(x text);
ALTER TABLE orders DROP COLUMN note;
DELETE FROM orders WHERE id = 900001;
SELECT dblink_disconnect(n) FROM unnest(ARRAY['b','c','d','e']) n;
