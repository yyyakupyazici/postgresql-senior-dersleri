-- Ders 13 — Eski veriyi silmek: DELETE vs DROP/DETACH partition
-- İkisi de ROLLBACK ile geri alınıyor, dosya tekrar tekrar çalıştırılabilir.
SET search_path = ders13;
SET timezone = 'UTC';
\pset pager off
\timing on
CHECKPOINT;   -- full page write etkisini iki tarafta eşitlemek için

\echo '=== R1: Partition''sız tabloda Ocak''ı DELETE ile sil'
BEGIN;
SELECT pg_current_wal_insert_lsn() AS lsn_once \gset
DELETE FROM events_plain WHERE created_at < '2026-02-01';
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_insert_lsn(), :'lsn_once')) AS uretilen_wal;
ROLLBACK;

CHECKPOINT;
\echo '=== R2: Partition''lı tabloda Ocak''ı DETACH + DROP ile sil'
BEGIN;
SELECT pg_current_wal_insert_lsn() AS lsn_once \gset
ALTER TABLE events DETACH PARTITION events_2026_01;
DROP TABLE events_2026_01;
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_insert_lsn(), :'lsn_once')) AS uretilen_wal;
\echo '--- DETACH/DROP sırasında parent üzerinde tutulan lock (aynı transaction içinden bakıyoruz)'
SELECT relation::regclass AS tablo, mode, granted
FROM pg_locks
WHERE locktype = 'relation' AND pid = pg_backend_pid()
  AND relation::regclass::text IN ('events', 'events_2026_01')
ORDER BY 1, 2;
ROLLBACK;
\timing off

\echo '=== R3: DELETE''yi gerçekten COMMIT edersek: dead tuple, boyut, vacuum işi'
DELETE FROM events_plain WHERE created_at < '2026-02-01';
SELECT pg_stat_force_next_flush();
SELECT n_live_tup, n_dead_tup, pg_size_pretty(pg_relation_size('events_plain')) AS heap_boyutu
FROM pg_stat_user_tables WHERE relid = 'events_plain'::regclass;
\timing on
VACUUM (VERBOSE) events_plain;
\timing off
SELECT pg_size_pretty(pg_relation_size('events_plain')) AS vacuum_sonrasi_heap;
-- Geri koy (sonraki dosyalar için)
INSERT INTO events_plain SELECT * FROM events_2026_01;
VACUUM ANALYZE events_plain;
