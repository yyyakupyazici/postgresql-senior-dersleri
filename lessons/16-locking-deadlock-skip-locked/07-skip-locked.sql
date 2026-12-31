-- Ders 16 / 07: FOR UPDATE SKIP LOCKED ile iş kuyruğu
-- psql -h localhost -U postgres -d dersler -f 07-skip-locked.sql
SET search_path = ders16, public;
DROP INDEX IF EXISTS jobs_pending_idx;   -- tekrar çalıştırılabilir olsun
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=worker_b');

\echo ===== 5.1 Worker B 10 isi aldi ve isliyor (transaction acik) =====
SELECT dblink_exec('b', 'BEGIN');
SELECT * FROM dblink('b', $q$
  SELECT id FROM ders16.jobs
  WHERE status = 'pending' AND queue = 'invoice'
  ORDER BY id LIMIT 10
  FOR UPDATE SKIP LOCKED $q$) AS t(id bigint);

\echo ===== 5.2 Worker A: ayni sorgu, SKIP LOCKED -> B nin satirlarini atlar =====
SELECT id FROM jobs
WHERE status = 'pending' AND queue = 'invoice'
ORDER BY id LIMIT 10
FOR UPDATE SKIP LOCKED;

\echo ===== 5.3 Worker A: NOWAIT -> hemen hata (55P03) =====
SELECT id FROM jobs
WHERE status = 'pending' AND queue = 'invoice'
ORDER BY id LIMIT 10
FOR UPDATE NOWAIT;

SELECT dblink_exec('b', 'ROLLBACK');
SELECT dblink_disconnect('b');

\echo ===== 5.4 Claim sorgusunun plani: index YOK (sadece PK) =====
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id FROM jobs
WHERE status = 'pending' AND queue = 'invoice'
ORDER BY id LIMIT 10
FOR UPDATE SKIP LOCKED;

\echo ===== 5.5 Partial index: sadece bekleyen isler =====
CREATE INDEX jobs_pending_idx ON jobs (queue, id) WHERE status = 'pending';
SELECT pg_size_pretty(pg_relation_size('jobs_pkey'))        AS pk_boyut,
       pg_size_pretty(pg_relation_size('jobs_pending_idx')) AS partial_boyut;

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id FROM jobs
WHERE status = 'pending' AND queue = 'invoice'
ORDER BY id LIMIT 10
FOR UPDATE SKIP LOCKED;

\echo ===== 5.6 Tam claim: kilitle + isaretle + dondur (tek ifade) =====
BEGIN;
WITH c AS (
  SELECT id FROM jobs
  WHERE status = 'pending' AND queue = 'invoice'
  ORDER BY id LIMIT 5
  FOR UPDATE SKIP LOCKED
)
UPDATE jobs j
SET status = 'running', locked_by = 'worker-a'
FROM c WHERE j.id = c.id
RETURNING j.id, j.payload;
ROLLBACK;
