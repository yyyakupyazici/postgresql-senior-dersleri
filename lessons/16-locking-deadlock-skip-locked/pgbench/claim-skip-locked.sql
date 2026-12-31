BEGIN;
WITH c AS (
  SELECT id FROM ders16.jobs
  WHERE status = 'pending' AND queue = 'invoice'
  ORDER BY id LIMIT 1
  FOR UPDATE SKIP LOCKED
), upd AS (
  UPDATE ders16.jobs j SET status = 'done', locked_by = 'pgbench-' || :client_id, done_at = now()
  FROM c WHERE j.id = c.id
  RETURNING j.id
)
INSERT INTO ders16.claim_log (job_id, worker) SELECT id, :client_id FROM upd;
-- "iş": 10 ms (kilit bu süre boyunca tutuluyor)
SELECT pg_sleep(0.01);
END;
