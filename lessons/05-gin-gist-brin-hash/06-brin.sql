-- Ders 05 - BRIN
SET search_path = ders05, public;
SET max_parallel_workers_per_gather = 0;
DROP INDEX IF EXISTS eo_btree, eo_brin, eo_brin16, eo_brin_x, eo_dev_ts, es_brin;

\echo '--- 1) Fiziksel sıra ile değer sırası ne kadar uyumlu?'
SELECT tablename, attname, round(correlation::numeric, 4) AS correlation
FROM pg_stats WHERE schemaname = 'ders05' AND tablename LIKE 'event%' AND attname IN ('ts','device_id') ORDER BY 1, 2;

\echo '--- 2) 1 saatlik pencere: index yok'
EXPLAIN (ANALYZE, BUFFERS) SELECT avg(val) FROM event_ordered WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';

\echo '--- 3) B-tree'
CREATE INDEX eo_btree ON event_ordered (ts);
EXPLAIN (ANALYZE, BUFFERS) SELECT avg(val) FROM event_ordered WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
SELECT pg_relation_size('eo_btree') AS btree_bytes;
DROP INDEX eo_btree;

\echo '--- 4) BRIN, pages_per_range = 128 (varsayılan)'
CREATE INDEX eo_brin ON event_ordered USING brin (ts) WITH (autosummarize = on);
EXPLAIN (ANALYZE, BUFFERS) SELECT avg(val) FROM event_ordered WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
SELECT pg_relation_size('eo_brin') AS brin128_bytes;

\echo '--- 5) BRIN, pages_per_range = 16'
DROP INDEX eo_brin;
CREATE INDEX eo_brin16 ON event_ordered USING brin (ts) WITH (pages_per_range = 16, autosummarize = on);
EXPLAIN (ANALYZE, BUFFERS) SELECT avg(val) FROM event_ordered WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
SELECT pg_relation_size('eo_brin16') AS brin16_bytes;

\echo '--- 6) Karışık tabloda BRIN: planner ne diyor, zorlarsak ne oluyor?'
CREATE INDEX es_brin ON event_shuffled USING brin (ts);
EXPLAIN SELECT avg(val) FROM event_shuffled WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS) SELECT avg(val) FROM event_shuffled WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
RESET enable_seqscan;

\echo '--- 7) Özetlenmemiş (unsummarized) kuyruk'
DROP TABLE IF EXISTS event_new;
CREATE TABLE event_new (LIKE event_ordered) WITH (autovacuum_enabled = off);
CREATE INDEX en_brin ON event_new USING brin (ts) WITH (pages_per_range = 16);
INSERT INTO event_new SELECT * FROM event_ordered ORDER BY id;
ANALYZE event_new;
SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT avg(val) FROM event_new WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
SELECT brin_summarize_new_values('en_brin') AS ozetlenen_aralik;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT avg(val) FROM event_new WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';

\echo '--- 8) BRIN in katili: eski sayfalardaki boşluklara yeni satır yazılması'
DELETE FROM event_new WHERE id % 100 = 0;       -- tek tek silme (%1), her sayfada boşluk açar
VACUUM event_new;                              -- boşluklar yeniden kullanılabilir oldu
INSERT INTO event_new                          -- yeni (Mayıs) satırları bu boşluklara yerleşir
SELECT 2000000 + g, 1, timestamptz '2026-05-01 00:00+03' + g * interval '5 seconds', 0 FROM generate_series(1, 20000) g;
ANALYZE event_new;
SELECT round(correlation::numeric, 3) AS correlation FROM pg_stats
WHERE schemaname = 'ders05' AND tablename = 'event_new' AND attname = 'ts';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT avg(val) FROM event_new WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
\echo '--- 8b) REINDEX işe yarar mı?'
REINDEX INDEX en_brin;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT avg(val) FROM event_new WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
\echo '--- 8c) minmax-multi (PG14+): aralık başına birden çok min/max'
DROP INDEX en_brin;
CREATE INDEX en_brin_multi ON event_new USING brin (ts timestamptz_minmax_multi_ops) WITH (pages_per_range = 16);
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) SELECT avg(val) FROM event_new WHERE ts >= '2026-03-01 10:00+03' AND ts < '2026-03-01 11:00+03';
SELECT pg_size_pretty(pg_relation_size('en_brin_multi')) AS multi_boyut;
