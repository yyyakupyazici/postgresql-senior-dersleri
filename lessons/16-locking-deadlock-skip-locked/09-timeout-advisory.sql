-- Ders 16 / 09: Timeout'lar ve advisory lock'lar
-- psql -h localhost -U postgres -d dersler -f 09-timeout-advisory.sql
SET search_path = ders16, public;
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=zombi_b');

\echo ===== 6.1 statement_timeout: sorgu cok uzun surerse (57014) =====
SET statement_timeout = '300ms';
SELECT count(*) FROM orders o1 JOIN orders o2 ON o1.customer_id = o2.customer_id;
RESET statement_timeout;

\echo ===== 6.2 lock_timeout vs statement_timeout: hangisi once? =====
SELECT dblink_exec('b', 'BEGIN');
SELECT dblink_exec('b', 'UPDATE ders16.accounts SET balance = balance WHERE id = 3');
SET lock_timeout = '200ms';
SET statement_timeout = '5s';
\timing on
UPDATE accounts SET balance = balance + 1 WHERE id = 3;    -- 200 ms sonra: lock timeout (55P03)
\timing off
RESET lock_timeout; RESET statement_timeout;
SELECT dblink_exec('b', 'ROLLBACK');

\echo ===== 6.3 idle_in_transaction_session_timeout: unutulmus transaction oldurulur =====
SELECT dblink_exec('b', 'SET idle_in_transaction_session_timeout = ''500ms''');
SELECT dblink_exec('b', 'BEGIN');
SELECT dblink_exec('b', 'UPDATE ders16.accounts SET balance = balance WHERE id = 4');
SELECT pg_sleep(0.8);
SELECT count(*) AS zombi_b_hala_var FROM pg_stat_activity WHERE application_name = 'zombi_b';
SELECT dblink_exec('b', 'SELECT 1');   -- bağlantı sunucu tarafından kapatıldı (FATAL 25P03)
SELECT dblink_disconnect('b');

\echo ===== 6.4 Advisory lock: tek seferde bir scheduler =====
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=pod_b');
-- Anahtar: uygulamanın seçtiği bigint. hashtext ile isimden üretmek yaygın.
SELECT hashtext('gece-fatura-job') AS anahtar \gset
BEGIN;
SELECT pg_try_advisory_xact_lock(:anahtar) AS pod_a_aldi_mi;
SELECT * FROM dblink('b', 'SELECT pg_try_advisory_xact_lock(' || :anahtar || ')') AS t(pod_b_aldi_mi boolean);
SELECT locktype, classid, objid, mode, granted FROM pg_locks WHERE locktype = 'advisory';
COMMIT;   -- xact lock transaction bitince kendiliğinden bırakılır
SELECT * FROM dblink('b', 'SELECT pg_try_advisory_xact_lock(' || :anahtar || ')') AS t(pod_b_simdi_aldi_mi boolean);

\echo ===== 6.5 Session-level advisory lock: unlock unutulursa baglanti omru boyunca kalir =====
SELECT pg_advisory_lock(:anahtar);
SELECT count(*) AS hala_tutuluyor FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid();
SELECT pg_advisory_unlock(:anahtar);
SELECT dblink_disconnect('b');
