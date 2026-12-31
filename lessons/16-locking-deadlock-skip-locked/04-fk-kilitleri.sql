-- Ders 16 / 04: Foreign key'in gizli satır kilidi (FOR KEY SHARE)
-- psql -h localhost -U postgres -d dersler -f 04-fk-kilitleri.sql
SET search_path = ders16, public;
\pset null '∅'
SELECT dblink_connect('b', 'dbname=' || current_database() || ' user=' || current_user || ' application_name=siparis_b');

\echo ===== 3.1 B: musteri 42 icin siparis ekliyor, transaction acik =====
SELECT dblink_exec('b', 'BEGIN');
SELECT dblink_exec('b', 'INSERT INTO ders16.orders VALUES (900042, 42, 99.90, now())');
-- FK kontrolü parent satırı FOR KEY SHARE ile kilitledi:
SELECT locked_row, modes FROM pgrowlocks('ders16.customers');

\echo ===== 3.2 A: ayni musteri satirini guncellemeye calisiyor (lock_timeout 500ms) =====
SET lock_timeout = '500ms';
\timing on
-- (a) key olmayan kolon: FOR NO KEY UPDATE, FOR KEY SHARE ile çakışmaz -> beklemez
UPDATE customers SET last_seen = now(), name = 'Yeni Ad' WHERE id = 42;
-- (b) UNIQUE kolon ama değer aynı: key "değişmediği" için yine NO KEY UPDATE
UPDATE customers SET email = email WHERE id = 42;
-- (c) UNIQUE kolon gerçekten değişiyor: FOR UPDATE gerekir -> bekler -> 55P03
UPDATE customers SET email = 'yeni42@ornek.com' WHERE id = 42;
-- (d) Silme: FOR UPDATE -> bekler
DELETE FROM customers WHERE id = 42;
-- (e) Açık SELECT ... FOR UPDATE (JPA @Lock(PESSIMISTIC_WRITE) bunu üretir) -> bekler
SELECT id FROM customers WHERE id = 42 FOR UPDATE;
-- (f) FOR NO KEY UPDATE yeterliyse onu iste -> beklemez
SELECT id FROM customers WHERE id = 42 FOR NO KEY UPDATE;
\timing off
RESET lock_timeout;

SELECT dblink_exec('b', 'ROLLBACK');
SELECT dblink_disconnect('b');
