-- Ders 17 — Bölüm 5: VACUUM'un ikinci işi: visibility map. Index-only scan onsuz "index-only" değildir.
\timing on
SET search_path = ders17, public;

-- events hiç VACUUM görmedi (append-only, autovacuum kapalı): VM bomboş
SELECT * FROM pg_visibility_map_summary('events');

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT device_id, created_at FROM events WHERE device_id BETWEEN 100 AND 140;

VACUUM (ANALYZE) events;
SELECT * FROM pg_visibility_map_summary('events');

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT device_id, created_at FROM events WHERE device_id BETWEEN 100 AND 140;

-- Yeni yazılan her satır, yazıldığı page'in all-visible bitini düşürür:
UPDATE events SET payload = 'x' WHERE id % 200 = 0;   -- %0,5 satır ama dağınık
SELECT * FROM pg_visibility_map_summary('events');
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT device_id, created_at FROM events WHERE device_id BETWEEN 100 AND 140;

-- PG13+: insert-only tablolar da autovacuum'u tetikler (autovacuum_vacuum_insert_*).
-- n_ins_since_vacuum bu sayaçtır. PG12 ve öncesinde append-only tablo wraparound'a kadar vacuum görmezdi.
SELECT relname, n_ins_since_vacuum, n_mod_since_analyze, last_vacuum, last_autovacuum
FROM pg_stat_user_tables WHERE schemaname = 'ders17' ORDER BY relname;
