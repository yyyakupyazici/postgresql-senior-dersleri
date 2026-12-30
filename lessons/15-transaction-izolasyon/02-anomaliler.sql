-- Ders 15 — anomaliler, iki oturumla. A = bu psql oturumu, B = dblink bağlantısı 'b'.
-- psql -h localhost -U postgres -d dersler -f 02-anomaliler.sql
SET search_path = ders15, public;
\pset footer off
SELECT dblink_connect('b', 'dbname=dersler user=postgres host=localhost application_name=oturum_B');
SELECT dblink_exec('b', 'SET search_path = ders15');
UPDATE accounts SET balance = 1000 WHERE id IN (1, 2);
UPDATE on_call SET on_duty = true;

\echo
\echo ===== 1.1 READ COMMITTED: non-repeatable read =====
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT 'A ilk okuma' AS adim, balance FROM accounts WHERE id = 1;
SELECT dblink_exec('b', 'UPDATE accounts SET balance = balance - 300 WHERE id = 1');  -- B autocommit
SELECT 'A ikinci okuma' AS adim, balance FROM accounts WHERE id = 1;
COMMIT;

\echo ===== 1.2 REPEATABLE READ: aynı senaryo =====
UPDATE accounts SET balance = 1000 WHERE id = 1;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT 'A ilk okuma' AS adim, balance FROM accounts WHERE id = 1;
SELECT dblink_exec('b', 'UPDATE accounts SET balance = balance - 300 WHERE id = 1');
SELECT 'A ikinci okuma' AS adim, balance FROM accounts WHERE id = 1;
COMMIT;
SELECT 'commit sonrası' AS adim, balance FROM accounts WHERE id = 1;

\echo ===== 1.3 Phantom: RC görür, RR görmez =====
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT 'RC once' AS adim, count(*) FROM accounts WHERE branch = 7 AND balance > 9990;
SELECT dblink_exec('b', $$INSERT INTO accounts VALUES (900001,'yeni',7,9999)$$);
SELECT 'RC sonra' AS adim, count(*) FROM accounts WHERE branch = 7 AND balance > 9990;
COMMIT;
DELETE FROM accounts WHERE id > 900000;
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT 'RR once' AS adim, count(*) FROM accounts WHERE branch = 7 AND balance > 9990;
SELECT dblink_exec('b', $$INSERT INTO accounts VALUES (900002,'yeni',7,9999)$$);
SELECT 'RR sonra' AS adim, count(*) FROM accounts WHERE branch = 7 AND balance > 9990;
COMMIT;
DELETE FROM accounts WHERE id > 900000;

\echo
\echo ===== 2.1 LOST UPDATE (READ COMMITTED, uygulamada oku-hesapla-yaz) =====
UPDATE accounts SET balance = 1000 WHERE id = 1;
-- İki istek de "bakiye + 100" yapmak istiyor. Java'da: findById -> setBalance(b+100) -> save
BEGIN;                                                          -- A
SELECT balance AS a_okudu FROM accounts WHERE id = 1 \gset
SELECT dblink_exec('b', 'BEGIN');                                -- B (RC)
SELECT * FROM dblink('b', 'SELECT balance FROM accounts WHERE id = 1') AS t(b_okudu numeric);
UPDATE accounts SET balance = :a_okudu + 100 WHERE id = 1;       -- A yazar (1100)
COMMIT;
SELECT dblink_exec('b', 'UPDATE accounts SET balance = 1000 + 100 WHERE id = 1');  -- B kendi okuduğuyla yazar
SELECT dblink_exec('b', 'COMMIT');
SELECT 'beklenen 1200' AS not_, balance FROM accounts WHERE id = 1;

\echo ===== 2.2 Aynısı, B REPEATABLE READ =====
UPDATE accounts SET balance = 1000 WHERE id = 1;
BEGIN;
SELECT balance AS a_okudu FROM accounts WHERE id = 1 \gset
SELECT dblink_exec('b', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT * FROM dblink('b', 'SELECT balance FROM accounts WHERE id = 1') AS t(b_okudu numeric);
UPDATE accounts SET balance = :a_okudu + 100 WHERE id = 1;
COMMIT;
SELECT dblink_exec('b', 'UPDATE accounts SET balance = 1000 + 100 WHERE id = 1', false) AS b_update;
SELECT dblink_error_message('b');
SELECT dblink_exec('b', 'ROLLBACK');
SELECT 'B retry etmeli' AS not_, balance FROM accounts WHERE id = 1;

\echo ===== 2.3 READ COMMITTED tek ifade: UPDATE ... WHERE yeniden değerlendirilir =====
UPDATE accounts SET balance = 150 WHERE id = 2;
BEGIN;                                                            -- A 100 çekiyor, kilidi tutuyor
UPDATE accounts SET balance = balance - 100 WHERE id = 2 AND balance >= 100;
-- B de 100 çekmek istiyor; A'nın row lock'unu bekler (async gönderiyoruz)
SELECT dblink_send_query('b', 'UPDATE accounts SET balance = balance - 100 WHERE id = 2 AND balance >= 100');
SELECT pg_sleep(0.3);
SELECT pid, wait_event_type, wait_event, state, left(query, 60) AS query
FROM pg_stat_activity WHERE application_name = 'oturum_B';
COMMIT;                                                           -- A bitti: B uyanır, satırın YENİ halini (50) tekrar kontrol eder
SELECT * FROM dblink_get_result('b', false) AS t(sonuc text);
SELECT * FROM dblink_get_result('b', false) AS t(sonuc text);
SELECT 'negatife düşmedi' AS not_, balance FROM accounts WHERE id = 2;

\echo
\echo ===== 3.1 WRITE SKEW, REPEATABLE READ: iki doktor aynı anda nöbetten çıkıyor =====
-- Kural: vardiyada en az 1 nöbetçi. Uygulama: say, >=2 ise kendini çıkar.
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT 'A sayar' AS adim, count(*) FROM on_call WHERE shift_id = 1234 AND on_duty;
SELECT dblink_exec('b', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT * FROM dblink('b', 'SELECT count(*) FROM on_call WHERE shift_id = 1234 AND on_duty') AS t(b_sayar bigint);
UPDATE on_call SET on_duty = false WHERE shift_id = 1234 AND doctor = 'alice';
SELECT dblink_exec('b', $$UPDATE on_call SET on_duty = false WHERE shift_id = 1234 AND doctor = 'bob'$$);
COMMIT;
SELECT dblink_exec('b', 'COMMIT', false) AS b_commit;
SELECT 'nöbetçi kalmadı!' AS not_, count(*) FILTER (WHERE on_duty) AS nobetci FROM on_call WHERE shift_id = 1234;

\echo ===== 3.2 WRITE SKEW, SERIALIZABLE =====
UPDATE on_call SET on_duty = true WHERE shift_id = 1234;
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT 'A sayar' AS adim, count(*) FROM on_call WHERE shift_id = 1234 AND on_duty;
SELECT dblink_exec('b', 'BEGIN ISOLATION LEVEL SERIALIZABLE');
SELECT * FROM dblink('b', 'SELECT count(*) FROM on_call WHERE shift_id = 1234 AND on_duty') AS t(b_sayar bigint);
UPDATE on_call SET on_duty = false WHERE shift_id = 1234 AND doctor = 'alice';
SELECT dblink_exec('b', $$UPDATE on_call SET on_duty = false WHERE shift_id = 1234 AND doctor = 'bob'$$);
COMMIT;
SELECT dblink_exec('b', 'COMMIT', false) AS b_commit;
SELECT dblink_error_message('b');
SELECT dblink_exec('b', 'ROLLBACK');
SELECT 'kural korundu' AS not_, count(*) FILTER (WHERE on_duty) AS nobetci FROM on_call WHERE shift_id = 1234;

SELECT dblink_disconnect('b');
UPDATE on_call SET on_duty = true;
