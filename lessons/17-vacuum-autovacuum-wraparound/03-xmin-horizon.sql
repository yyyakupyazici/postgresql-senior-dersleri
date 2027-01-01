-- Ders 17 — Bölüm 3: VACUUM'u kör eden şey: xmin horizon (uzun transaction, replication slot, prepared tx)
\timing on
SET search_path = ders17, public;

-- İkinci oturum: "rapor" — REPEATABLE READ snapshot'ı alıp açık bırakıyor (IDE'de unutulmuş BEGIN gibi)
SELECT dblink_connect('rapor', 'host=localhost dbname=dersler user=postgres application_name=uzun_rapor');
SELECT dblink_exec('rapor', 'BEGIN ISOLATION LEVEL REPEATABLE READ');
SELECT * FROM dblink('rapor', 'SELECT count(*) FROM ders17.orders') AS t(c bigint);  -- snapshot artık sabit

-- Biz iş yapmaya devam ediyoruz: 200.000 satır güncelle
UPDATE orders SET amount = amount + 1 WHERE id % 5 = 0;
SELECT pg_stat_force_next_flush();

-- VACUUM çalışıyor ama temizleyemiyor:
VACUUM (VERBOSE) orders;

-- Suçluyu bul: backend_xmin'i en yaşlı olan oturum
SELECT pid, application_name, state, backend_xmin, age(backend_xmin) AS xmin_yasi,
       now() - xact_start AS tx_suresi, left(query, 40) AS son_sorgu
FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL
ORDER BY age(backend_xmin) DESC;

-- Horizon'ı tutabilecek diğer 3 kaynak (hepsini izle):
SELECT slot_name, slot_type, active, xmin, catalog_xmin FROM pg_replication_slots;   -- replication slot
SELECT gid, prepared, age(transaction) AS yas FROM pg_prepared_xacts;                -- unutulmuş 2PC
-- (standby'da hot_standby_feedback=on ise replikadaki sorgular primary'deki horizon'ı tutar)

-- Raporu kapat, VACUUM'u tekrar çalıştır
SELECT dblink_exec('rapor', 'COMMIT');
SELECT dblink_disconnect('rapor');
VACUUM (VERBOSE) orders;
