-- Ders 16 / 02: Tablo kilitleri, satır kilitleri ve "kim kimi bekliyor?"
-- psql -h localhost -U postgres -d dersler -f 02-lock-modlari.sql
-- Oturum A = bu psql. Oturum B ve C = dblink bağlantıları.
SET search_path = ders16, public;
\pset null '∅'
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=oturum_b');
SELECT dblink_connect('c', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=oturum_c');
SET application_name = 'oturum_a';

\echo ===== 1.1 SELECT ve UPDATE hangi kilitleri alır? =====
BEGIN;
SELECT balance FROM accounts WHERE id = 1;
UPDATE accounts SET balance = balance - 1 WHERE id = 1;
SELECT locktype, relation::regclass AS nesne, mode, granted
FROM pg_locks
WHERE pid = pg_backend_pid() AND locktype <> 'virtualxid'
ORDER BY locktype, relation::regclass::text;
-- Dikkat: id=1 satırının kilidi pg_locks'ta YOK. Satır kilidi tuple header'da (xmax) duruyor.
ROLLBACK;

\echo ===== 1.2 Dört satır kilidi modu (pgrowlocks ile) =====
-- Kilitleri B alıyor, A (başka bir oturum) pgrowlocks ile bakıyor.
SELECT dblink_exec('b', 'BEGIN');
SELECT * FROM dblink('b', 'SELECT id FROM ders16.accounts WHERE id = 10 FOR KEY SHARE') AS t(id bigint);
SELECT * FROM dblink('b', 'SELECT id FROM ders16.accounts WHERE id = 11 FOR SHARE') AS t(id bigint);
SELECT * FROM dblink('b', 'SELECT id FROM ders16.accounts WHERE id = 12 FOR NO KEY UPDATE') AS t(id bigint);
SELECT * FROM dblink('b', 'SELECT id FROM ders16.accounts WHERE id = 13 FOR UPDATE') AS t(id bigint);
SELECT dblink_exec('b', 'UPDATE ders16.accounts SET balance = balance + 1 WHERE id = 14');   -- key olmayan kolon
SELECT dblink_exec('b', 'UPDATE ders16.accounts SET id = 100014 WHERE id = 15');             -- PK değişiyor
SELECT dblink_exec('b', 'DELETE FROM ders16.accounts WHERE id = 16');
-- pgrowlocks tabloyu baştan sona okur: prod'da büyük tabloda çalıştırma!
SELECT locked_row, multi, modes FROM pgrowlocks('ders16.accounts') ORDER BY locked_row;
SELECT dblink_exec('b', 'ROLLBACK');

\echo ===== 1.3 Bekleme: B satırı tutuyor, C bekliyor, A izliyor =====
SELECT dblink_exec('b', 'BEGIN');
SELECT dblink_exec('b', 'UPDATE ders16.accounts SET balance = balance - 100 WHERE id = 1');
SELECT dblink_send_query('c', 'UPDATE ders16.accounts SET balance = balance + 100 WHERE id = 1');
SELECT pg_sleep(0.3);

SELECT pid, application_name AS app, state, wait_event_type, wait_event,
       pg_blocking_pids(pid) AS bekledigi, left(query, 60) AS sorgu
FROM pg_stat_activity
WHERE application_name IN ('oturum_b', 'oturum_c')
ORDER BY application_name;

SELECT a.application_name AS app, l.locktype, l.relation::regclass AS nesne,
       l.page, l.tuple, l.transactionid AS xid, l.mode, l.granted
FROM pg_locks l JOIN pg_stat_activity a USING (pid)
WHERE a.application_name IN ('oturum_b', 'oturum_c')
  AND l.locktype IN ('transactionid', 'tuple')
ORDER BY app, l.locktype;

SELECT dblink_exec('b', 'COMMIT');
SELECT * FROM dblink_get_result('c') AS t(sonuc text);
SELECT id, balance FROM accounts WHERE id = 1;     -- 10000: -100 + 100

SELECT dblink_disconnect('b');
SELECT dblink_disconnect('c');
