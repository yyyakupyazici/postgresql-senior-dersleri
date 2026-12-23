-- Ders 10 — auto_explain overhead'i: log_analyze açıkken eşiğin ALTINDAKİ sorgular da ölçülür!
\timing on
SET max_parallel_workers_per_gather = 0;
SET jit = off;
-- Isınma
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;

\echo '--- 1) auto_explain yok'
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;

LOAD 'auto_explain';
SET auto_explain.log_min_duration = '10s';   -- hiçbir şey LOG'lanmayacak
SET auto_explain.log_analyze = on;
SET auto_explain.log_timing = on;
\echo '--- 2) log_analyze=on, log_timing=on (hiçbir şey loglanmıyor ama ölçülüyor)'
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;

SET auto_explain.log_timing = off;
\echo '--- 3) log_analyze=on, log_timing=off'
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;

SET auto_explain.sample_rate = 0.1;
\echo '--- 4) log_timing=on + sample_rate=0.1 (sorguların ~%10u ölçülür)'
SET auto_explain.log_timing = on;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;
