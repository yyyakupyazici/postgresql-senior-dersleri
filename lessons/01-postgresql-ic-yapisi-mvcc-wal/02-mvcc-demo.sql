-- Ders 01 / Demo 1: UPDATE aslında "yeni satır yaz + eskisini öldür"dür
\echo '--- 1) UPDATE öncesi: id=1 satırı'
SELECT ctid, xmin, xmax, * FROM accounts WHERE id = 1;

\echo '--- 2) txid ve UPDATE'
BEGIN;
SELECT txid_current() AS benim_txid;
UPDATE accounts SET balance = balance - 100 WHERE id = 1;
SELECT ctid, xmin, xmax, * FROM accounts WHERE id = 1;
COMMIT;

\echo '--- 3) Sayfa 0 içinde ne var? (pageinspect) — eski versiyon hâlâ diskte'
SELECT lp, t_xmin, t_xmax, t_ctid,
       CASE WHEN (t_infomask2 & 16384) <> 0 THEN 'HOT_UPDATED' END AS hot_updated,
       CASE WHEN (t_infomask2 & 32768) <> 0 THEN 'HEAP_ONLY'   END AS heap_only
FROM heap_page_items(get_raw_page('accounts', 0))
WHERE lp = 1 OR t_ctid <> ('(0,' || lp || ')')::tid;

\echo '--- 4) Tüm tabloyu güncelle: tablo boyutu ve ölü satırlar'
SELECT pg_size_pretty(pg_relation_size('accounts')) AS once_boyut;
UPDATE accounts SET balance = balance + 1;
SELECT pg_size_pretty(pg_relation_size('accounts')) AS sonra_boyut;
SELECT tuple_count, dead_tuple_count, round(dead_tuple_percent::numeric,1) AS dead_pct,
       round(free_percent::numeric,1) AS free_pct
FROM pgstattuple('accounts');

\echo '--- 5) VACUUM: ölü satırları temizler ama dosyayı küçültmez'
VACUUM accounts;
SELECT pg_size_pretty(pg_relation_size('accounts')) AS vacuum_sonrasi_boyut;
SELECT tuple_count, dead_tuple_count, round(free_percent::numeric,1) AS free_pct
FROM pgstattuple('accounts');
