-- Ders 15 — SERIALIZABLE'ın maliyeti: SIRead (predicate) lock'lar, plan şekli ve false positive'ler.
-- psql -h localhost -U postgres -d dersler -f 03-serializable-kilitler.sql
SET search_path = ders15, public;
\pset footer off
DROP INDEX IF EXISTS on_call_shift_idx;
UPDATE on_call SET on_duty = true;
VACUUM ANALYZE on_call;
SELECT dblink_connect('b', 'dbname=dersler user=postgres host=localhost application_name=oturum_B');
SELECT dblink_exec('b', 'SET search_path = ders15');

\echo ===== 1) shift_id index YOK: plan ve alınan SIRead lock =====
BEGIN ISOLATION LEVEL SERIALIZABLE;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM on_call WHERE shift_id = 1234 AND on_duty;
SELECT locktype, relation::regclass, page, tuple, mode
FROM pg_locks WHERE pid = pg_backend_pid() AND mode = 'SIReadLock' ORDER BY 1, 2, 3, 4;
COMMIT;

\echo ===== 2) FARKLI vardiyalar (1234 ve 5678), index yok: mantıken çakışma yok =====
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) AS a_1234 FROM on_call WHERE shift_id = 1234 AND on_duty;
SELECT dblink_exec('b', 'BEGIN ISOLATION LEVEL SERIALIZABLE');
SELECT * FROM dblink('b', 'SELECT count(*) FROM on_call WHERE shift_id = 5678 AND on_duty') AS t(b_5678 bigint);
UPDATE on_call SET on_duty = false WHERE shift_id = 1234 AND doctor = 'alice';
SELECT dblink_exec('b', $$UPDATE on_call SET on_duty = false WHERE shift_id = 5678 AND doctor = 'bob'$$);
COMMIT;
SELECT dblink_exec('b', 'COMMIT', false) AS b_commit;
SELECT dblink_error_message('b') AS b_hata;
SELECT dblink_exec('b', 'ROLLBACK');

\echo ===== 3) Index ekleyelim =====
UPDATE on_call SET on_duty = true;
CREATE INDEX on_call_shift_idx ON on_call (shift_id);
VACUUM ANALYZE on_call;
BEGIN ISOLATION LEVEL SERIALIZABLE;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM on_call WHERE shift_id = 1234 AND on_duty;
SELECT locktype, relation::regclass, page, tuple, mode
FROM pg_locks WHERE pid = pg_backend_pid() AND mode = 'SIReadLock' ORDER BY 1, 2, 3, 4;
COMMIT;

\echo ===== 4) Aynı farklı-vardiya senaryosu, index VAR =====
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) AS a_1234 FROM on_call WHERE shift_id = 1234 AND on_duty;
SELECT dblink_exec('b', 'BEGIN ISOLATION LEVEL SERIALIZABLE');
SELECT * FROM dblink('b', 'SELECT count(*) FROM on_call WHERE shift_id = 5678 AND on_duty') AS t(b_5678 bigint);
UPDATE on_call SET on_duty = false WHERE shift_id = 1234 AND doctor = 'alice';
SELECT dblink_exec('b', $$UPDATE on_call SET on_duty = false WHERE shift_id = 5678 AND doctor = 'bob'$$);
COMMIT;
SELECT dblink_exec('b', 'COMMIT', false) AS b_commit;

\echo ===== 5) Lock yükseltme (promotion) eşikleri =====
SHOW max_pred_locks_per_transaction;
SHOW max_pred_locks_per_relation;
SHOW max_pred_locks_per_page;
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM on_call WHERE shift_id BETWEEN 1 AND 3000 AND on_duty;   -- çok sayıda tuple okur
SELECT locktype, relation::regclass, count(*) FROM pg_locks
WHERE pid = pg_backend_pid() AND mode = 'SIReadLock' GROUP BY 1, 2 ORDER BY 1, 2;
COMMIT;

\echo ===== 6) Read-only + DEFERRABLE: hiç iptal edilmeyen rapor transactionı =====
BEGIN ISOLATION LEVEL SERIALIZABLE READ ONLY DEFERRABLE;
SELECT count(*) FILTER (WHERE on_duty) AS nobetci FROM on_call;
SELECT count(*) AS siread FROM pg_locks WHERE pid = pg_backend_pid() AND mode = 'SIReadLock';
COMMIT;

SELECT dblink_disconnect('b');
UPDATE on_call SET on_duty = true;
