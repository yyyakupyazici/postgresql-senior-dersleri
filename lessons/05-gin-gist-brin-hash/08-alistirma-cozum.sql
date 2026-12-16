-- Ders 05 - Alıştırma çözümü
SET search_path = ders05, public;
SET max_parallel_workers_per_gather = 0;
SET timezone = 'Europe/Istanbul';
DROP INDEX IF EXISTS eo_dev_ts, eo_brin_x;
DROP TABLE IF EXISTS price_history;

\echo '--- 1a) BRIN(ts): tek cihazın son 24 saati'
DROP INDEX IF EXISTS eo_brin16;
CREATE INDEX eo_brin_x ON event_ordered USING brin (ts) WITH (pages_per_range = 16);
EXPLAIN (ANALYZE, BUFFERS) SELECT ts, val FROM event_ordered
WHERE device_id = 42 AND ts >= '2026-03-01 00:00+03' AND ts < '2026-03-02 00:00+03';
\echo '--- 1b) B-tree (device_id, ts)'
CREATE INDEX eo_dev_ts ON event_ordered (device_id, ts);
EXPLAIN (ANALYZE, BUFFERS) SELECT ts, val FROM event_ordered
WHERE device_id = 42 AND ts >= '2026-03-01 00:00+03' AND ts < '2026-03-02 00:00+03';
SELECT relname, pg_size_pretty(pg_relation_size(oid)) AS boyut FROM pg_class WHERE relname IN ('eo_dev_ts','eo_brin_x') ORDER BY 1;

\echo '--- 2) Fiyat geçmişi: aynı ürünün geçerlilik aralıkları çakışamaz'
CREATE TABLE price_history (
    product_id bigint        NOT NULL,
    price      numeric(12,2) NOT NULL,
    valid      tstzrange     NOT NULL CHECK (NOT isempty(valid)),
    CONSTRAINT price_no_overlap EXCLUDE USING gist (product_id WITH =, valid WITH &&)
);
INSERT INTO price_history VALUES (1, 100, '[2026-01-01, 2026-06-01)');
INSERT INTO price_history VALUES (1, 120, '[2026-06-01,)');             -- bitişik, açık uçlu: geçer
INSERT INTO price_history VALUES (1, 110, '[2026-08-01, 2026-09-01)');   -- HATA beklenir
SELECT price FROM price_history WHERE product_id = 1 AND valid @> timestamptz '2026-07-15';
\echo '--- 2b) Yeni fiyat: aynı transaction içinde eskisini kapat, yenisini aç'
BEGIN;
UPDATE price_history SET valid = tstzrange(lower(valid), '2026-08-01', '[)') WHERE product_id = 1 AND upper_inf(valid);
INSERT INTO price_history VALUES (1, 110, '[2026-08-01,)');
COMMIT;
SELECT * FROM price_history ORDER BY lower(valid);
