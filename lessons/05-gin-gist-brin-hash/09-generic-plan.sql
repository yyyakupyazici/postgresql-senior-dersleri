-- Ders 05 - GIN + LIMIT + generic plan tuzağı (Spring'de parametreli sorgu)
-- Önce 02-gin-jsonb.sql çalışmış olmalı.
SET search_path = ders05, public;
SET max_parallel_workers_per_gather = 0;
PREPARE q(jsonb, int) AS SELECT id FROM product WHERE attrs @> $1 ORDER BY id LIMIT $2;
\echo '--- 1) Custom plan'
SET plan_cache_mode = force_custom_plan;
EXPLAIN (ANALYZE, BUFFERS) EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
\echo '--- 2) Generic plan'
SET plan_cache_mode = force_generic_plan;
EXPLAIN (ANALYZE, BUFFERS) EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
DEALLOCATE q;
PREPARE q(jsonb, int) AS SELECT id FROM product WHERE attrs @> $1 ORDER BY id LIMIT $2;
\echo '--- 3) auto: 8 çalıştırma sonunda ne seçti?'
SET plan_cache_mode = auto;
\o /dev/null
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
EXECUTE q('{"brand":"marka42","color":"mavi","stock":977}', 20);
\o
SELECT generic_plans, custom_plans FROM pg_prepared_statements WHERE name = 'q';
\echo '--- 4) Çözüm: önce GIN ile bul (MATERIALIZED), sonra sırala'
SET plan_cache_mode = force_generic_plan;
PREPARE q2(jsonb, int) AS
WITH hit AS MATERIALIZED (SELECT id FROM product WHERE attrs @> $1)
SELECT id FROM hit ORDER BY id LIMIT $2;
EXPLAIN (ANALYZE, BUFFERS) EXECUTE q2('{"brand":"marka42","color":"mavi","stock":977}', 20);
