-- Ders 10 — auto_explain: yavaş sorgunun PLANINI, o an, prod'da yakalamak
-- Prod'da: shared_preload_libraries = 'pg_stat_statements,auto_explain' (ya da session_preload_libraries)
-- Demoda: sadece bu oturum için LOAD (superuser gerekir) ve log'u NOTICE olarak istemciye bas.
LOAD 'auto_explain';
SET auto_explain.log_level = notice;          -- demoya özel; prod'da varsayılan LOG (sunucu log'una)
SET auto_explain.log_min_duration = '100ms';  -- bundan yavaş her sorgunun planı log'lanır
SET auto_explain.log_analyze = on;            -- gerçek satır sayıları (sorguyu YAVAŞLATIR, bkz. 06)
SET auto_explain.log_buffers = on;
SET auto_explain.log_timing = off;            -- düğüm başına saat ölçümü kapalı: overhead'in büyük kısmı burada
SET auto_explain.log_format = text;

-- 1) Eşik altı: log yok
SELECT id, total FROM ders10.orders WHERE id = 42;

-- 2) Eşik üstü: plan NOTICE olarak gelir
SELECT customer_id, count(*) AS adet, sum(total) AS ciro
FROM ders10.orders GROUP BY customer_id ORDER BY ciro DESC LIMIT 3;

-- 3) Fonksiyon içindeki yavaş sorgu: varsayılan olarak sadece dış çağrı görünür
SET auto_explain.log_min_duration = '20ms';
SELECT * FROM ders10.musteri_ozet(42);

SET auto_explain.log_nested_statements = on;  -- şimdi içerideki sorgunun planı da gelir
SELECT * FROM ders10.musteri_ozet(42);

-- 4) Parametreler (PG 16+): prepared statement'larda hangi değerle yavaşladığını gör
SET auto_explain.log_nested_statements = off;
SET auto_explain.log_parameter_max_length = 64;   -- -1 = tamamı (varsayılan), 0 = hiç
PREPARE musteri_siparis(bigint) AS
  SELECT id, status, total, created_at FROM ders10.orders
  WHERE customer_id = $1 ORDER BY created_at DESC LIMIT 10;
EXECUTE musteri_siparis(4711);
