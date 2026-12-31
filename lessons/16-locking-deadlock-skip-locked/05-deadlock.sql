-- Ders 16 / 05: Deadlock üretmek, okumak, önlemek
-- psql -h localhost -U postgres -d dersler -f 05-deadlock.sql
SET search_path = ders16, public;
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=transfer_b');
SET application_name = 'transfer_a';

SELECT deadlocks AS deadlock_once FROM pg_stat_database WHERE datname = current_database() \gset

\echo ===== 4.1 Ters sirada kilit: A 1->2, B 2->1 =====
-- A'nın deadlock_timeout'u kısa: deadlock kontrolünü önce A yapar, kurban A olur.
SET deadlock_timeout = '200ms';
BEGIN;
UPDATE accounts SET balance = balance - 50 WHERE id = 1;          -- A: 1'i kilitledi
SELECT dblink_exec('b', 'BEGIN');
SELECT dblink_exec('b', 'UPDATE ders16.accounts SET balance = balance - 70 WHERE id = 2');  -- B: 2'yi kilitledi
SELECT dblink_send_query('b', 'UPDATE ders16.accounts SET balance = balance + 70 WHERE id = 1'); -- B: 1'i bekliyor
SELECT pg_sleep(0.1);
UPDATE accounts SET balance = balance + 50 WHERE id = 2;          -- A: 2'yi bekliyor -> döngü!
ROLLBACK;
SELECT * FROM dblink_get_result('b') AS t(sonuc text);            -- B kazandı
SELECT * FROM dblink_get_result('b') AS t(sonuc text);            -- (sonucu boşalt)
SELECT dblink_exec('b', 'COMMIT');
RESET deadlock_timeout;
SELECT pg_stat_force_next_flush();   -- sayaçları hemen paylaşılan belleğe yaz (PG15+)

SELECT deadlocks - :deadlock_once AS yeni_deadlock FROM pg_stat_database WHERE datname = current_database();
SELECT id, balance FROM accounts WHERE id IN (1, 2) ORDER BY id;   -- sadece B'nin transferi uygulandı

\echo ===== 4.2 Cozum 1: kilitleri her zaman ayni sirada al (ORDER BY id FOR UPDATE) =====
-- Uygulama hangi yönde transfer yaparsa yapsın önce küçük id kilitlenir; döngü kurulamaz.
BEGIN;
SELECT id FROM accounts WHERE id IN (2, 1) ORDER BY id FOR NO KEY UPDATE;
UPDATE accounts SET balance = balance - 50 WHERE id = 2;
UPDATE accounts SET balance = balance + 50 WHERE id = 1;
COMMIT;

\echo ===== 4.3 Cozum 2: tek ifade, tek kilit sirasi =====
-- Tek UPDATE de satırları planın döndürdüğü sırada kilitler; sıra garanti DEĞİL.
-- Sırayı CTE'de ORDER BY ... FOR UPDATE ile sabitle, sonra güncelle:
WITH kilit AS (
  SELECT id FROM accounts WHERE id IN (1, 2) ORDER BY id FOR NO KEY UPDATE
)
UPDATE accounts a
SET balance = a.balance + CASE a.id WHEN 1 THEN -25 ELSE 25 END
FROM kilit WHERE a.id = kilit.id;

SELECT id, balance FROM accounts WHERE id IN (1, 2) ORDER BY id;
SELECT dblink_disconnect('b');
