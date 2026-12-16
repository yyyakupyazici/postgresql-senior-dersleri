-- Ders 05 - GiST: aralık çakışması, EXCLUDE, en yakın komşu
SET search_path = ders05, public;
SET max_parallel_workers_per_gather = 0;
DROP TABLE IF EXISTS booking, courier;
CREATE TABLE booking (
    id      bigint GENERATED ALWAYS AS IDENTITY,
    room_id int       NOT NULL,
    during  tstzrange NOT NULL
);
-- 1000 oda x 365 gün; her gün 14:00 - ertesi gün 11:00
INSERT INTO booking (room_id, during)
SELECT r, tstzrange(d + interval '14 hours', d + interval '35 hours', '[)')
FROM generate_series(1, 1000) r,
     generate_series(timestamptz '2026-01-01 00:00+03', timestamptz '2026-12-31 00:00+03', interval '1 day') d;
ANALYZE booking;

\echo '--- 1) Çakışma sorgusu, index yok'
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM booking
WHERE room_id = 42 AND during && tstzrange('2026-05-10 12:00+03', '2026-05-12 10:00+03');

\echo '--- 2) EXCLUDE constraint = kural + index'
ALTER TABLE booking ADD CONSTRAINT booking_no_overlap EXCLUDE USING gist (room_id WITH =, during WITH &&);
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM booking
WHERE room_id = 42 AND during && tstzrange('2026-05-10 12:00+03', '2026-05-12 10:00+03');

\echo '--- 3) Çakışan rezervasyon (HATA beklenir), bitişik olan geçer'
INSERT INTO booking (room_id, during) VALUES (42, '[2026-05-10 12:00+03, 2026-05-10 15:00+03)');
INSERT INTO booking (room_id, during) VALUES (42, '[2026-05-10 11:00+03, 2026-05-10 14:00+03)');

\echo '--- 4) En yakın 5 kurye (KNN)'
CREATE TABLE courier AS
SELECT g AS id, point(28.5 + random(), 40.8 + random() * 0.5) AS pos FROM generate_series(1, 300000) g;
ANALYZE courier;
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM courier ORDER BY pos <-> point(29.0, 41.0) LIMIT 5;
CREATE INDEX courier_pos ON courier USING gist (pos);
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM courier ORDER BY pos <-> point(29.0, 41.0) LIMIT 5;
SELECT pg_size_pretty(pg_relation_size('booking_no_overlap')) AS exclude_index;
