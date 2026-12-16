-- Ders 05 - GIN'in yazma bedeli ve pending list (fastupdate)
SET search_path = ders05, public;
DROP TABLE IF EXISTS w_none, w_btree, w_gin_fast, w_gin_nofast;
CREATE TABLE w_none       (LIKE product);
CREATE TABLE w_btree      (LIKE product);
CREATE TABLE w_gin_fast   (LIKE product) WITH (autovacuum_enabled = off);
CREATE TABLE w_gin_nofast (LIKE product);
CREATE INDEX ON w_btree ((attrs->>'brand'));
CREATE INDEX w_gin_fast_i   ON w_gin_fast   USING gin (attrs);                            -- fastupdate = on (varsayılan)
CREATE INDEX w_gin_nofast_i ON w_gin_nofast USING gin (attrs) WITH (fastupdate = off);

\echo '--- 1) Aynı 20.000 satırlık INSERT: süre ve WAL'
EXPLAIN (ANALYZE, WAL, COSTS OFF, TIMING OFF) INSERT INTO w_none       SELECT * FROM product WHERE id <= 20000;
EXPLAIN (ANALYZE, WAL, COSTS OFF, TIMING OFF) INSERT INTO w_btree      SELECT * FROM product WHERE id <= 20000;
EXPLAIN (ANALYZE, WAL, COSTS OFF, TIMING OFF) INSERT INTO w_gin_fast   SELECT * FROM product WHERE id <= 20000;
EXPLAIN (ANALYZE, WAL, COSTS OFF, TIMING OFF) INSERT INTO w_gin_nofast SELECT * FROM product WHERE id <= 20000;

\echo '--- 2) Pending list: şu an kaç sayfa/satır bekliyor?'
SELECT pending_head, n_pending_pages, n_pending_tuples FROM gin_metapage_info(get_raw_page('w_gin_fast_i', 0));
ANALYZE w_gin_fast;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT id FROM w_gin_fast WHERE attrs @> '{"brand":"marka42"}';

\echo '--- 3) Pending list boşaltılınca aynı sorgu'
SELECT gin_clean_pending_list('w_gin_fast_i') AS temizlenen_sayfa;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT id FROM w_gin_fast WHERE attrs @> '{"brand":"marka42"}';
