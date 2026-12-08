-- Ders 01 / Demo 4: Uzun açık kalan transaction VACUUM'u kör eder
-- TERMINAL A'da çalıştır ve AÇIK BIRAK:
--   BEGIN ISOLATION LEVEL REPEATABLE READ;
--   SELECT count(*) FROM accounts;   -- snapshot alındı, xmin tutuluyor
--
-- TERMINAL B'de bu dosyayı çalıştır:
UPDATE accounts SET balance = balance + 1 WHERE id <= 20000;
VACUUM (VERBOSE) accounts;

-- Kim tutuyor? Prod'da ilk bakacağın sorgu:
SELECT pid, usename, application_name, state,
       now() - xact_start AS tx_suresi,
       backend_xmin, left(query, 60) AS son_sorgu
FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY age(backend_xmin) DESC;
-- Terminal A'da COMMIT/ROLLBACK yapıp VACUUM'u tekrar çalıştır: ölü satırlar temizlenir.
