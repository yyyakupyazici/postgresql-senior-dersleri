-- Ders 15 — Alıştırma çözümü. Önce 05-alistirma.sql çalıştırılmış olmalı.
SET search_path = ders15, public;
\pset footer off
SELECT dblink_connect('b', 'dbname=dersler user=postgres host=localhost application_name=oturum_B');
SELECT dblink_exec('b', 'SET search_path = ders15, public');
\set kontrol 'SELECT count(*) FROM room_bookings WHERE room_id = 1 AND tstzrange(starts_at, ends_at) && tstzrange(''2027-01-05 10:00+03'',''2027-01-05 11:00+03'')'
\set ekle 'INSERT INTO room_bookings (room_id, starts_at, ends_at) VALUES (1, ''2027-01-05 10:00+03'', ''2027-01-05 11:00+03'')'

\echo ===== 1) READ COMMITTED =====
BEGIN;
:kontrol;
SELECT dblink_exec('b', 'BEGIN');
SELECT * FROM dblink('b', :'kontrol') AS t(b_gordu bigint);
:ekle;
SELECT dblink_exec('b', :'ekle');
COMMIT;
SELECT dblink_exec('b', 'COMMIT');
SELECT 'cift rezervasyon' AS not_, count(*) FROM room_bookings WHERE room_id = 1 AND starts_at = '2027-01-05 10:00+03';
DELETE FROM room_bookings WHERE starts_at >= '2027-01-01';

\echo ===== 2) SERIALIZABLE =====
BEGIN ISOLATION LEVEL SERIALIZABLE;
:kontrol;
SELECT dblink_exec('b', 'BEGIN ISOLATION LEVEL SERIALIZABLE');
SELECT * FROM dblink('b', :'kontrol') AS t(b_gordu bigint);
:ekle;
SELECT dblink_exec('b', :'ekle');
COMMIT;
SELECT dblink_exec('b', 'COMMIT', false) AS b_commit;
SELECT dblink_error_message('b') AS b_hata;
SELECT dblink_exec('b', 'ROLLBACK');
SELECT 'tek rezervasyon' AS not_, count(*) FROM room_bookings WHERE room_id = 1 AND starts_at = '2027-01-05 10:00+03';
DELETE FROM room_bookings WHERE starts_at >= '2027-01-01';

\echo ===== 3) Bonus: exclusion constraint, READ COMMITTED =====
CREATE EXTENSION IF NOT EXISTS btree_gist;
ALTER TABLE room_bookings ADD CONSTRAINT no_overlap
  EXCLUDE USING gist (room_id WITH =, tstzrange(starts_at, ends_at) WITH &&);
BEGIN;
:ekle;
SELECT dblink_send_query('b', :'ekle');          -- B, A'nın commit'ini bekler
SELECT pg_sleep(0.3);
SELECT wait_event_type, wait_event FROM pg_stat_activity WHERE application_name = 'oturum_B';
COMMIT;
SELECT * FROM dblink_get_result('b', false) AS t(sonuc text);
SELECT dblink_error_message('b') AS b_hata;
SELECT * FROM dblink_get_result('b', false) AS t(sonuc text);
SELECT 'tek rezervasyon' AS not_, count(*) FROM room_bookings WHERE room_id = 1 AND starts_at = '2027-01-05 10:00+03';
SELECT dblink_disconnect('b');

/* ===== Bu dosyanın gerçek çıktısı (PG 16.16, kısaltılmış) =====
SET
 SET
===== 1) READ COMMITTED =====
BEGIN
 count
     0
 BEGIN
 b_gordu
       0
INSERT 0 1
 INSERT 0 1
COMMIT
 COMMIT
       not_       | count
------------------+-------
 cift rezervasyon |     2
DELETE 2
===== 2) SERIALIZABLE =====
BEGIN
 count
     0
 BEGIN
 b_gordu
       0
INSERT 0 1
 INSERT 0 1
COMMIT
psql:06-alistirma-cozum.sql:29: NOTICE:  could not serialize access due to read/write dependencies among transactions
DETAIL:  Reason code: Canceled on identification as a pivot, during commit attempt.
HINT:  The transaction might succeed if retried.
 b_commit
 ERROR
                                        b_hata
 ERROR:  could not serialize access due to read/write dependencies among transactions+
 DETAIL:  Reason code: Canceled on identification as a pivot, during commit attempt. +
 HINT:  The transaction might succeed if retried.
 ROLLBACK
      not_       | count
-----------------+-------
 tek rezervasyon |     1
DELETE 1
===== 3) Bonus: exclusion constraint, READ COMMITTED =====
CREATE EXTENSION
ALTER TABLE
BEGIN
INSERT 0 1
 dblink_send_query
                 1
 pg_sleep

 wait_event_type |  wait_event
-----------------+---------------
 Lock            | transactionid
COMMIT
psql:06-alistirma-cozum.sql:45: NOTICE:  conflicting key value violates exclusion constraint "no_overlap"
DETAIL:  Key (room_id, tstzrange(starts_at, ends_at))=(1, ["2027-01-05 10:00:00+03","2027-01-05 11:00:00+03")) conflicts with existing key (room_id, tstzrange(s
 sonuc
                                                                                                                    b_hata
 ERROR:  conflicting key value violates exclusion constraint "no_overlap"                                                                                       
 DETAIL:  Key (room_id, tstzrange(starts_at, ends_at))=(1, ["2027-01-05 10:00:00+03","2027-01-05 11:00:00+03")) conflicts with existing key (room_id, tstzrange(
 sonuc
      not_       | count
-----------------+-------
 tek rezervasyon |     1
 dblink_disconnect
*/
