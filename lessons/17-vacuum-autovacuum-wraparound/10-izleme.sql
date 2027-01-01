-- Ders 17 — Bölüm 8: Prod izleme sorguları (dashboard / alarm için)
SET search_path = ders17, public;

-- (1) En çok dead tuple taşıyan tablolar + son (auto)vacuum
SELECT schemaname || '.' || relname AS tablo, n_live_tup, n_dead_tup,
       round(100.0 * n_dead_tup / nullif(n_live_tup + n_dead_tup, 0), 1) AS dead_pct,
       last_vacuum, last_autovacuum, autovacuum_count
FROM pg_stat_user_tables ORDER BY n_dead_tup DESC LIMIT 10;

-- (2) xmin horizon'ı tutan her şey, yaşa göre (ALARM: yaş > 10M veya tx süresi > 15 dk)
SELECT 'backend' AS kaynak, pid::text AS kim, application_name AS detay, age(backend_xmin) AS yas, now() - xact_start AS sure
FROM pg_stat_activity WHERE backend_xmin IS NOT NULL
UNION ALL
SELECT 'slot', slot_name, slot_type || CASE WHEN active THEN ' (aktif)' ELSE ' (PASİF!)' END,
       greatest(age(xmin), age(catalog_xmin)), NULL
FROM pg_replication_slots WHERE xmin IS NOT NULL OR catalog_xmin IS NOT NULL
UNION ALL
SELECT 'prepared_xact', gid, owner::text, age(transaction), now() - prepared FROM pg_prepared_xacts
ORDER BY yas DESC NULLS LAST;

-- (3) Şu an çalışan vacuum'lar ve ilerlemesi
SELECT p.pid, p.relid::regclass AS tablo, p.phase,
       round(100.0 * p.heap_blks_scanned / nullif(p.heap_blks_total, 0), 1) AS taranan_pct,
       p.index_vacuum_count, a.wait_event, now() - a.xact_start AS sure, left(a.query, 60) AS query
FROM pg_stat_progress_vacuum p JOIN pg_stat_activity a USING (pid);

-- (4) Wraparound: veritabanı başına (ALARM: > %50 autovacuum_freeze_max_age uyarı, > 1B kritik)
SELECT datname, age(datfrozenxid) AS xid_yasi, mxid_age(datminmxid) AS mxid_yasi,
       2147483647 - age(datfrozenxid) AS kalan_xid
FROM pg_database ORDER BY 2 DESC;

-- (5) "autovacuum geldi ama iptal edildi" izleri: log'da 'canceling autovacuum task' ara.
--     Kim iptal ettirir? Tabloya ACCESS EXCLUSIVE isteyen DDL / LOCK TABLE / TRUNCATE.
--     Wraparound vacuum'u iptal edilemez: DDL onu bekler (ve DDL'in arkasındaki herkes, Ders 16).

-- (6) Autovacuum worker'ları dolu mu? (hepsi doluysa kuyrukta bekleyen tablolar var demektir)
SELECT count(*) AS calisan_worker, current_setting('autovacuum_max_workers') AS max_worker
FROM pg_stat_activity WHERE backend_type = 'autovacuum worker';
