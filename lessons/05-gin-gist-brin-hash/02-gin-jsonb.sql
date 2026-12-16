-- Ders 05 - GIN + JSONB
SET search_path = ders05, public;
SET max_parallel_workers_per_gather = 0;      -- planlar sade kalsın
DROP INDEX IF EXISTS product_attrs_ops, product_attrs_path;
\timing off

\echo '--- 1) Index yok'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product WHERE attrs @> '{"brand":"marka42","color":"mavi"}';

\echo '--- 2) jsonb_ops (varsayılan)'
CREATE INDEX product_attrs_ops ON product USING gin (attrs);
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product WHERE attrs @> '{"brand":"marka42","color":"mavi"}';

\echo '--- 3) jsonb_path_ops'
BEGIN;
DROP INDEX product_attrs_ops;
CREATE INDEX product_attrs_path ON product USING gin (attrs jsonb_path_ops);
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product WHERE attrs @> '{"brand":"marka42","color":"mavi"}';
\echo '--- 3b) path_ops anahtar varlığını (?) karşılamaz'
EXPLAIN SELECT id FROM product WHERE attrs ? 'indirim';
SELECT pg_size_pretty(pg_relation_size('product_attrs_path')) AS path_ops;
COMMIT;

CREATE INDEX product_attrs_ops ON product USING gin (attrs);
SELECT relname, pg_size_pretty(pg_relation_size(oid)) AS boyut FROM pg_class
WHERE relname IN ('product', 'product_attrs_ops', 'product_attrs_path', 'product_pkey') ORDER BY 1;

\echo '--- 4) TUZAK: ->> ile eşitlik GIN kullanmaz (iki GIN index de var)'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product WHERE attrs->>'brand' = 'marka42';

\echo '--- 4b) Aynı soru, @> ile'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product WHERE attrs @> '{"brand":"marka42"}';

\echo '--- 5) TUZAK: seçici olmayan anahtar'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product WHERE attrs @> '{"color":"mavi"}';

\echo '--- 6) Sayısal aralık: @> karşılamaz, expression B-tree gerekir'
EXPLAIN SELECT id FROM product WHERE (attrs->>'stock')::int > 995;
