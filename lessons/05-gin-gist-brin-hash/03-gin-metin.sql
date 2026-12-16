-- Ders 05 - GIN ile metin: full-text ve trigram
SET search_path = ders05, public;
SET max_parallel_workers_per_gather = 0;
DROP INDEX IF EXISTS product_descr_fts, product_name_trgm;

\echo '--- 1) Dil konfigürasyonu: kök bulma'
SELECT to_tsvector('turkish', 'hızlı kargolar')          AS turkish,
       to_tsvector('simple',  'hızlı kargolar')          AS simple,
       to_tsvector('turkish', 'hızlı kargolar') @@ to_tsquery('turkish', 'kargo') AS turkish_bulur,
       to_tsvector('simple',  'hızlı kargolar') @@ to_tsquery('simple', 'kargo')  AS simple_bulur;

\echo '--- 2) FTS, index yok'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product
WHERE to_tsvector('turkish', descr) @@ websearch_to_tsquery('turkish', 'titanyum kablosuz');

\echo '--- 3) FTS, GIN expression index'
CREATE INDEX product_descr_fts ON product USING gin (to_tsvector('turkish', descr));
ANALYZE product;
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM product
WHERE to_tsvector('turkish', descr) @@ websearch_to_tsquery('turkish', 'titanyum kablosuz');

\echo '--- 4) TUZAK: tek argümanlı to_tsvector index ifadesiyle eşleşmez'
EXPLAIN SELECT id FROM product WHERE to_tsvector(descr) @@ websearch_to_tsquery('turkish', 'titanyum');

\echo '--- 5) Trigram: LIKE %abc%'
EXPLAIN (ANALYZE, BUFFERS) SELECT id, name FROM product WHERE name ILIKE '%52340%';
CREATE INDEX product_name_trgm ON product USING gin (name gin_trgm_ops);
EXPLAIN (ANALYZE, BUFFERS) SELECT id, name FROM product WHERE name ILIKE '%52340%';

\echo '--- 6) TUZAK: 3 karakterden kısa arama'
EXPLAIN (ANALYZE, BUFFERS) SELECT id, name FROM product WHERE name ILIKE '%a1%';

SELECT relname, pg_size_pretty(pg_relation_size(oid)) AS boyut FROM pg_class
WHERE relname IN ('product_descr_fts', 'product_name_trgm') ORDER BY 1;
