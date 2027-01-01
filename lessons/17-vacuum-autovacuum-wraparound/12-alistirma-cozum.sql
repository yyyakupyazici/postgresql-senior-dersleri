-- Ders 17 — Alıştırma çözümü
\timing on
SET search_path = ders17, public;

-- G1: VACUUM temizleyemiyor: "N are dead but not yet removable"
VACUUM (VERBOSE) sessions;
SELECT pid, application_name, state, age(backend_xmin) AS xmin_yasi, now() - xact_start AS tx_suresi
FROM pg_stat_activity WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY age(backend_xmin) DESC LIMIT 1;
SELECT pg_terminate_backend(pid) FROM pg_stat_activity
WHERE application_name = 'admin_ide' AND state = 'idle in transaction';
SELECT pg_sleep(0.5);
VACUUM (VERBOSE) sessions;

-- G2: per-table autovacuum eşiği
SELECT tablo, n_dead_tup, esik FROM public.autovacuum_durumu WHERE tablo = 'ders17.sessions';
ALTER TABLE sessions SET (autovacuum_vacuum_scale_factor = 0.02, autovacuum_vacuum_threshold = 1000);
SELECT tablo, esik FROM public.autovacuum_durumu WHERE tablo = 'ders17.sessions';

-- G3: HOT: güncellenen kolon (last_seen) index'li => HOT imkânsız. Index'i kullanan sorgu yoksa düşür
--     (önce pg_stat_user_indexes.idx_scan ile kontrol et, Ders 6), fillfactor ile page'lerde yer bırak.
SELECT n_tup_upd, n_tup_hot_upd FROM pg_stat_user_tables WHERE relid = 'sessions'::regclass;  -- önce: HOT = 0
SELECT indexrelname, idx_scan FROM pg_stat_user_indexes WHERE relname = 'sessions';
DROP INDEX CONCURRENTLY sessions_last_seen_idx;
ALTER TABLE sessions SET (fillfactor = 90);
VACUUM FULL sessions;          -- fillfactor sadece YENİ yazılan page'lere uygulanır; burada lab olduğu için
                               -- yeniden yazıyoruz. Prod'da: pg_repack veya doğal churn'e bırak.
SELECT pg_stat_reset_single_table_counters('sessions'::regclass);
UPDATE sessions SET last_seen = now(), hits = hits + 1 WHERE id % 10 = 0;
SELECT pg_stat_force_next_flush();
SELECT n_tup_upd, n_tup_hot_upd, round(100.0 * n_tup_hot_upd / nullif(n_tup_upd, 0), 1) AS hot_pct
FROM pg_stat_user_tables WHERE relid = 'sessions'::regclass;

-- G4: parça parça silme (PG11+ PROCEDURE içinde COMMIT). Uygulamada: Spring'de her parça ayrı transaction.
CREATE OR REPLACE PROCEDURE public.purge_sessions(p_before timestamptz, p_batch int DEFAULT 10000)
LANGUAGE plpgsql AS $$
DECLARE n int; toplam int := 0;
BEGIN
  LOOP
    DELETE FROM ders17.sessions
    WHERE id IN (SELECT id FROM ders17.sessions WHERE created_at < p_before LIMIT p_batch);
    GET DIAGNOSTICS n = ROW_COUNT;
    toplam := toplam + n;
    COMMIT;                     -- her parça kendi transaction'ı: horizon ilerler, kilitler kısa
    EXIT WHEN n < p_batch;
  END LOOP;
  RAISE NOTICE 'silinen: %', toplam;
END $$;
CALL public.purge_sessions(now() - interval '30 days');
SELECT count(*) AS kalan, pg_size_pretty(pg_table_size('sessions')) AS boyut FROM sessions;
