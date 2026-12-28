-- Ders 13 — Alıştırma: uygulamadan gelen 4 sorgu. Hangisi pruning yapıyor?
-- Her biri için önce tahmin et, sonra EXPLAIN (ANALYZE, BUFFERS) ile doğrula, sonra düzelt.
SET search_path = ders13;
SET timezone = 'Europe/Istanbul';   -- uygulama sunucusunun oturumu
\pset pager off

\echo '=== A: Aylık rapor (Hibernate''ten, ay parametresi String)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM events
WHERE to_char(created_at, 'YYYY-MM') = '2026-05' AND event_type = 'order';

\echo '=== B: findById (Spring Data: repository.findById(id))'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM events WHERE id = 1234567;

\echo '=== C: LocalDateTime ile gelen parametre (timestamp without time zone)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT count(*) FROM events
WHERE created_at >= timestamp '2026-05-01 00:00' AND created_at < timestamp '2026-05-02 00:00';

\echo '=== D: Son 24 saatte bir müşteri (tarih Java tarafında hesaplanmış, BETWEEN ile)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
SELECT * FROM events
WHERE customer_id = 4242 AND created_at BETWEEN '2026-12-30 21:00+03' AND '2026-12-31 21:00+03';
