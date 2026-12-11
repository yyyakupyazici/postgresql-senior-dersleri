-- Ders 02 / Demo 5: Prod'da EXPLAIN kullanırken bilinmesi gerekenler

-- 5a) EXPLAIN ANALYZE DML'i GERÇEKTEN çalıştırır. Her zaman transaction içinde ve ROLLBACK ile.
BEGIN;
EXPLAIN (ANALYZE, BUFFERS, WAL)
UPDATE orders SET note = 'checked' WHERE status = 'FAILED';
ROLLBACK;

-- 5b) Ölçüm maliyeti: satır başına zaman ölçmek (TIMING) çok satırlı node'larda yavaşlatır
EXPLAIN (ANALYZE)              SELECT count(*) FROM orders WHERE amount > 10;
EXPLAIN (ANALYZE, TIMING OFF)  SELECT count(*) FROM orders WHERE amount > 10;

-- 5c) SETTINGS: plana etki eden, varsayılandan farklı ayarları planın altına yazar
SET random_page_cost = 1.1;
SET work_mem = '32MB';
EXPLAIN (SETTINGS) SELECT * FROM orders WHERE customer_id = 42;
RESET random_page_cost;
RESET work_mem;

-- 5d) Uygulama (JDBC) parametreli sorgu gönderir. Generic plan nasıl görünür? (PG16+)
EXPLAIN (GENERIC_PLAN) SELECT * FROM orders WHERE status = $1;
--     Somut değerle (custom plan) karşılaştır:
EXPLAIN SELECT * FROM orders WHERE status = 'FAILED';

-- 5e) Prepared statement: 5 custom plan'dan sonra planner generic plan'a geçmeyi değerlendirir
PREPARE by_status(text) AS SELECT count(*), sum(amount) FROM orders WHERE status = $1;
EXECUTE by_status('FAILED');  EXECUTE by_status('FAILED');  EXECUTE by_status('FAILED');
EXECUTE by_status('FAILED');  EXECUTE by_status('FAILED');  EXECUTE by_status('FAILED');
SELECT name, generic_plans, custom_plans FROM pg_prepared_statements;
EXPLAIN (ANALYZE, BUFFERS) EXECUTE by_status('FAILED');
-- Zorla generic plan: plan_cache_mode = force_generic_plan
SET plan_cache_mode = force_generic_plan;
EXPLAIN (ANALYZE, BUFFERS) EXECUTE by_status('FAILED');
RESET plan_cache_mode;
DEALLOCATE by_status;

-- 5f) Makine okunur format: araçlar (explain.dalibo.com, pgMustard) ve testler için
EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) SELECT * FROM orders WHERE id = 42;
