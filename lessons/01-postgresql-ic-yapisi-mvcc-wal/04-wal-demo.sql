-- Ders 01 / Demo 3: Her değişiklik önce WAL'a yazılır. Ne kadar WAL ürettik?
SHOW wal_level;
SHOW full_page_writes;

-- Checkpoint sonrası bir sayfaya ilk dokunuş = full page image (FPI). Etkisini görelim.
CHECKPOINT;
SELECT pg_current_wal_lsn() AS lsn_once \gset
UPDATE accounts SET balance = balance + 1 WHERE id <= 10000;
SELECT pg_current_wal_lsn() AS lsn_sonra \gset
SELECT :'lsn_once' AS lsn_once, :'lsn_sonra' AS lsn_sonra,
       pg_size_pretty(pg_wal_lsn_diff(:'lsn_sonra', :'lsn_once')) AS uretilen_wal_checkpoint_sonrasi;

-- Aynı UPDATE'i checkpoint olmadan tekrar: sayfalar zaten WAL'da tam imajla var
SELECT pg_current_wal_lsn() AS lsn_once2 \gset
UPDATE accounts SET balance = balance + 1 WHERE id <= 10000;
SELECT pg_current_wal_lsn() AS lsn_sonra2 \gset
SELECT pg_size_pretty(pg_wal_lsn_diff(:'lsn_sonra2', :'lsn_once2')) AS uretilen_wal_ikinci_kez;

-- WAL kayıtlarının türlerine bakalım (pg_walinspect, PG16+)
SELECT resource_manager, record_type, count(*) AS adet,
       pg_size_pretty(sum(record_length)) AS toplam,
       pg_size_pretty(sum(fpi_length))    AS fpi_toplam
FROM pg_get_wal_records_info(:'lsn_once', :'lsn_sonra')
GROUP BY 1, 2 ORDER BY sum(record_length) DESC LIMIT 6;
