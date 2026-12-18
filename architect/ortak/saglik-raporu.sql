-- Prod'da salt okunur çalıştırılabilir sağlık raporu: psql -X -f saglik-raporu.sql
\pset footer off
\echo '-- 1. En çok toplam süre yiyen sorgular'
SELECT left(regexp_replace(query, '\s+', ' ', 'g'), 70) AS sorgu, calls, round(total_exec_time) AS toplam_ms, round(mean_exec_time::numeric, 2) AS ort_ms,
       round((100 * total_exec_time / sum(total_exec_time) OVER ())::numeric, 1) AS yuzde, (shared_blks_hit + shared_blks_read) / greatest(calls, 1) AS buffer_cagri
FROM pg_stat_statements WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database()) ORDER BY total_exec_time DESC LIMIT 5;
\echo '-- 2. Kilit zincirinin kökü: kendisi beklemeyen ama başkasını bekleten'
WITH RECURSIVE z AS (
  SELECT a.pid AS bekleyen, unnest(pg_blocking_pids(a.pid)) AS pid FROM pg_stat_activity a WHERE a.wait_event_type = 'Lock'
  UNION SELECT z.bekleyen, unnest(pg_blocking_pids(z.pid)) FROM z)
SELECT b.pid AS kok_pid, b.application_name, b.state, (now() - b.xact_start)::interval(0) AS tx_yasi, count(DISTINCT z.bekleyen) AS beklettigi, left(b.query, 50) AS son_sorgu
FROM z JOIN pg_stat_activity b ON b.pid = z.pid WHERE cardinality(pg_blocking_pids(b.pid)) = 0 GROUP BY 1, 2, 3, 4, 6;
\echo '-- 3. Yaşlı transaction''lar'
SELECT pid, application_name, state, (now() - xact_start)::interval(0) AS yas FROM pg_stat_activity WHERE xact_start < now() - interval '1 minute' AND backend_type = 'client backend' ORDER BY xact_start LIMIT 5;
\echo '-- 4. Bağlantı doluluğu'
SELECT count(*) AS baglanti, current_setting('max_connections')::int AS sinir, count(*) FILTER (WHERE state = 'active') AS aktif, count(*) FILTER (WHERE state LIKE 'idle in%') AS idle_in_tx FROM pg_stat_activity WHERE backend_type = 'client backend';
\echo '-- 5. Vacuum borcu'
SELECT relname, n_live_tup AS canli, n_dead_tup AS olu, round(100.0 * n_dead_tup / greatest(n_live_tup + n_dead_tup, 1), 1) AS olu_yuzde, last_autovacuum::timestamp(0) FROM pg_stat_user_tables ORDER BY n_dead_tup DESC LIMIT 5;
\echo '-- 6. Seq scan ile çok satır okuyan büyük tablolar'
SELECT relname, seq_scan, seq_tup_read / greatest(seq_scan, 1) AS satir_scan, idx_scan, pg_size_pretty(pg_table_size(relid)) AS boyut FROM pg_stat_user_tables WHERE pg_table_size(relid) > 10e6 ORDER BY seq_tup_read DESC LIMIT 5;
\echo '-- 7. Wraparound, INVALID index, cache, slot'
SELECT (SELECT max(age(datfrozenxid)) FROM pg_database) AS en_yasli_xid,
       (SELECT count(*) FROM pg_index WHERE NOT indisvalid) AS invalid_index,
       (SELECT round(100.0 * blks_hit / greatest(blks_hit + blks_read, 1), 1) FROM pg_stat_database WHERE datname = current_database()) AS cache_hit,
       (SELECT coalesce(pg_size_pretty(max(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn))), '-') FROM pg_replication_slots) AS slot_tutulan_wal,
       (SELECT temp_files FROM pg_stat_database WHERE datname = current_database()) AS temp_dosya,
       (SELECT deadlocks FROM pg_stat_database WHERE datname = current_database()) AS deadlock;
