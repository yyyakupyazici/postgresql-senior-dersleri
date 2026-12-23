-- Ders 10 — pg_stat_statements'ı okumak. Önce: SELECT pg_stat_statements_reset(); ./02-workload.sh
\pset null '·'
\x off

-- A) Toplam süreye göre ilk 5: "Sunucunun zamanını kim yiyor?"  (ASIL sıralama budur)
SELECT queryid,
       calls,
       round(total_exec_time::numeric, 0)                       AS toplam_ms,
       round(mean_exec_time::numeric, 3)                        AS ort_ms,
       round((100 * total_exec_time / sum(total_exec_time) OVER ())::numeric, 1) AS yuzde,
       left(regexp_replace(query, '\s+', ' ', 'g'), 60)         AS sorgu
FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
ORDER BY total_exec_time DESC
LIMIT 5;

-- B) Ortalamaya göre ilk 5 + dağılım: "Tek tek en yavaşı hangisi, istikrarlı mı?"
SELECT calls,
       round(mean_exec_time::numeric, 2)   AS ort_ms,
       round(stddev_exec_time::numeric, 2) AS stddev_ms,
       round(min_exec_time::numeric, 2)    AS min_ms,
       round(max_exec_time::numeric, 2)    AS max_ms,
       left(regexp_replace(query, '\s+', ' ', 'g'), 50) AS sorgu
FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
ORDER BY mean_exec_time DESC
LIMIT 5;

-- C) I/O ve diske taşma: çağrı başına okunan sayfa, cache hit oranı, temp
SELECT calls,
       round((shared_blks_hit + shared_blks_read)::numeric / calls, 0)     AS sayfa_per_call,
       round(100.0 * shared_blks_hit / nullif(shared_blks_hit + shared_blks_read, 0), 1) AS hit_yuzde,
       temp_blks_written                                                AS temp_yazilan,
       round(rows::numeric / calls, 1)                                  AS satir_per_call,
       pg_size_pretty(wal_bytes)                                        AS wal,
       left(regexp_replace(query, '\s+', ' ', 'g'), 45)                 AS sorgu
FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
  AND calls > 1
ORDER BY shared_blks_hit + shared_blks_read DESC
LIMIT 6;

-- D) Planning de ölçülsün mü? (varsayılan kapalı)
SHOW pg_stat_statements.track_planning;
SHOW pg_stat_statements.max;
SELECT dealloc, stats_reset FROM pg_stat_statements_info;
