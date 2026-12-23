-- ===== KARŞILAŞTIR ===== (07-snapshot-ve-duzelt.sql ve ardından ./02-workload.sh çalıştırılmış olmalı)
SELECT left(regexp_replace(o.query, '\s+', ' ', 'g'), 40)          AS sorgu,
       o.calls                                                      AS calls,
       round(o.mean_exec_time::numeric, 3)                          AS once_ort_ms,
       round(n.mean_exec_time::numeric, 3)                          AS sonra_ort_ms,
       round(o.sayfa::numeric / o.calls)                            AS once_sayfa,
       round((n.shared_blks_hit + n.shared_blks_read)::numeric / n.calls) AS sonra_sayfa,
       o.temp_blks_written                                          AS once_temp,
       n.temp_blks_written                                          AS sonra_temp
FROM ders10.pgss_once o
JOIN pg_stat_statements n USING (queryid)
WHERE n.dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
  AND o.calls >= 10 AND o.query NOT ILIKE '%pg_stat%'
ORDER BY o.total_exec_time DESC;

-- Toplam sunucu süresi: önce / sonra (aynı yük)
SELECT round(sum(total_exec_time)::numeric) AS once_toplam_ms FROM ders10.pgss_once WHERE calls >= 10 AND query NOT ILIKE '%pg_stat%';
SELECT round(sum(total_exec_time)::numeric) AS sonra_toplam_ms FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database()) AND calls >= 10 AND query NOT ILIKE '%pg_stat%';

-- Geri al (demoyu tekrar etmek için)
-- ALTER ROLE postgres IN DATABASE dersler RESET work_mem;
-- DROP INDEX CONCURRENTLY ders10.orders_customer_created_idx;
