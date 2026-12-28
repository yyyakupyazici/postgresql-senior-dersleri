-- Ders 13 — Alıştırma çözümü
SET search_path = ders13;
SET timezone = 'Europe/Istanbul';
\pset pager off

\echo '=== A düzeltme: ay başı / sonraki ay başı (yarı açık aralık, timestamptz)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM events
WHERE created_at >= '2026-05-01 00:00+00' AND created_at < '2026-06-01 00:00+00'
  AND event_type = 'order';
\echo '--- sonuç aynı mı?'
SELECT (SELECT count(*) FROM events WHERE to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM') = '2026-05' AND event_type = 'order') AS eski,
       (SELECT count(*) FROM events WHERE created_at >= '2026-05-01 00:00+00' AND created_at < '2026-06-01 00:00+00' AND event_type = 'order') AS yeni;

\echo '=== B düzeltme: id''nin yanında created_at de gönder (composite key)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM events WHERE id = 1234567 AND created_at = '2026-04-25 07:28:56+00';

\echo '=== C düzeltme: timestamptz parametre (Java: Instant / OffsetDateTime)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM events
WHERE created_at >= timestamptz '2026-05-01 00:00+03' AND created_at < timestamptz '2026-05-02 00:00+03';
\echo '--- Aynı LocalDateTime, farklı oturum saat dilimi = farklı satırlar'
SET timezone = 'UTC';
SELECT 'UTC oturumu' AS oturum, min(created_at) AT TIME ZONE 'UTC' AS ilk_satir_utc, max(created_at) AT TIME ZONE 'UTC' AS son_satir_utc
FROM events WHERE created_at >= timestamp '2026-05-01 00:00' AND created_at < timestamp '2026-05-02 00:00';
SET timezone = 'Europe/Istanbul';
SELECT 'Istanbul oturumu' AS oturum, min(created_at) AT TIME ZONE 'UTC' AS ilk_satir_utc, max(created_at) AT TIME ZONE 'UTC' AS son_satir_utc
FROM events WHERE created_at >= timestamp '2026-05-01 00:00' AND created_at < timestamp '2026-05-02 00:00';
