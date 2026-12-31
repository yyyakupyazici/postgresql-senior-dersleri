-- Ders 16 / Alıştırma çözümü: lease'li iş kuyruğu
-- psql -h localhost -U postgres -d dersler -f 11-alistirma-cozum.sql   (01-setup.sql'den sonra)
SET search_path = ders16, public;

-- 1) Kolonlar: PG11+ sabit DEFAULT'lu ADD COLUMN tabloyu yeniden yazmaz, ama ACCESS EXCLUSIVE ister.
--    now() volatile değil (stable): transaction başındaki değer bir kez hesaplanıp metadata'ya yazılır.
SET lock_timeout = '2s';
ALTER TABLE jobs
  ADD COLUMN IF NOT EXISTS attempts    int         NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS run_after   timestamptz NOT NULL DEFAULT now(),
  ADD COLUMN IF NOT EXISTS lease_until timestamptz;
RESET lock_timeout;
UPDATE jobs SET status = 'pending', locked_by = NULL, done_at = NULL WHERE id > 180000;

-- 5) Index'ler: claim için pending + (queue, run_after, id); reaper için running + lease_until.
DROP INDEX IF EXISTS jobs_pending_idx;
CREATE INDEX IF NOT EXISTS jobs_claim_idx  ON jobs (queue, run_after, id) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS jobs_reaper_idx ON jobs (lease_until)          WHERE status = 'running';
VACUUM ANALYZE jobs;

-- 2) claim: kısa transaction. Kilit sadece bu UPDATE süresince; iş transaction DIŞINDA yapılır.
CREATE OR REPLACE FUNCTION claim(p_queue text, p_worker text, p_n int)
RETURNS SETOF jobs LANGUAGE sql AS $$
  WITH c AS (
    SELECT id FROM jobs
    WHERE status = 'pending' AND queue = p_queue AND run_after <= now()
    ORDER BY run_after, id
    LIMIT p_n
    FOR UPDATE SKIP LOCKED
  )
  UPDATE jobs j
  SET status = 'running', locked_by = p_worker,
      lease_until = now() + interval '5 minutes', attempts = j.attempts + 1
  FROM c WHERE j.id = c.id
  RETURNING j.*;
$$;

-- 3) complete: lease'i kaybetmiş (reaper geri almış, başka worker almış) worker 'done' yazamaz.
CREATE OR REPLACE FUNCTION complete(p_id bigint, p_worker text)
RETURNS boolean LANGUAGE sql AS $$
  WITH u AS (
    UPDATE jobs SET status = 'done', done_at = now(), lease_until = NULL
    WHERE id = p_id AND status = 'running' AND locked_by = p_worker
    RETURNING 1
  ) SELECT count(*) = 1 FROM u;
$$;

-- 4) reaper: SKIP LOCKED burada da var, iki reaper aynı anda çalışırsa birbirini beklemesin.
CREATE OR REPLACE FUNCTION reap() RETURNS TABLE (geri_alinan bigint, olen bigint) LANGUAGE sql AS $$
  WITH c AS (
    SELECT id FROM jobs
    WHERE status = 'running' AND lease_until < now()
    FOR UPDATE SKIP LOCKED
  ), u AS (
    UPDATE jobs j
    SET status      = CASE WHEN j.attempts >= 3 THEN 'dead' ELSE 'pending' END,
        run_after   = now() + interval '30 seconds' * power(2, j.attempts),
        locked_by   = NULL,
        lease_until = NULL
    FROM c WHERE j.id = c.id
    RETURNING j.status
  )
  SELECT count(*) FILTER (WHERE status = 'pending'), count(*) FILTER (WHERE status = 'dead') FROM u;
$$;

\echo ===== Test: iki worker 3 er is aliyor, cakisma yok =====
BEGIN;
SELECT id, locked_by, attempts FROM claim('invoice', 'w1', 3);
SELECT id, locked_by, attempts FROM claim('invoice', 'w2', 3);
COMMIT;

\echo ===== Test: w1 isini bitirir, w2 olur (lease dolar), reaper geri alir =====
SELECT complete(min(id), 'w1') AS w1_bitirdi FROM jobs WHERE locked_by = 'w1';
SELECT complete(min(id), 'w1') AS w1_baskasinin_isini_bitiremez FROM jobs WHERE locked_by = 'w2';
UPDATE jobs SET lease_until = now() - interval '1 second' WHERE locked_by = 'w2';  -- w2 öldü varsayalım
SELECT * FROM reap();
SELECT id, status, attempts, run_after > now() AS backoff_var FROM jobs WHERE id IN (SELECT id FROM jobs WHERE attempts > 0) ORDER BY id;

\echo ===== Plan: claim =====
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id FROM jobs
WHERE status = 'pending' AND queue = 'invoice' AND run_after <= now()
ORDER BY run_after, id LIMIT 10 FOR UPDATE SKIP LOCKED;

\echo ===== Plan: reaper =====
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT id FROM jobs WHERE status = 'running' AND lease_until < now() FOR UPDATE SKIP LOCKED;

-- Temizlik (diğer demolar için eski haline dön)
DROP FUNCTION claim, complete, reap;
DROP INDEX jobs_claim_idx, jobs_reaper_idx;
ALTER TABLE jobs DROP COLUMN attempts, DROP COLUMN run_after, DROP COLUMN lease_until;
UPDATE jobs SET status = 'pending', locked_by = NULL, done_at = NULL WHERE id > 180000;
