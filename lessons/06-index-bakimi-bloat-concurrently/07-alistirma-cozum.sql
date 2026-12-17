-- Alıştırma: 8 index'ten hangileri gider?
SET search_path = ders06, public;
DROP TABLE IF EXISTS payment;
CREATE TABLE payment (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id bigint NOT NULL, provider_ref text NOT NULL, status text NOT NULL, created_at timestamptz NOT NULL);
INSERT INTO payment (order_id, provider_ref, status, created_at)
SELECT 1 + g % 250000, md5(g::text), CASE WHEN g % 200 = 0 THEN 'FAILED' ELSE 'OK' END,
       timestamptz '2026-01-01 00:00+03' + g * interval '30 seconds'
FROM generate_series(1, 500000) g;
CREATE INDEX        payment_order        ON payment (order_id);
CREATE INDEX        payment_order_status ON payment (order_id, status);
CREATE UNIQUE INDEX payment_ref_uq       ON payment (provider_ref);
CREATE INDEX        payment_ref          ON payment (provider_ref);
CREATE INDEX        payment_failed       ON payment (created_at) WHERE status = 'FAILED';
CREATE INDEX        payment_created      ON payment (created_at);
CREATE INDEX        payment_created_desc ON payment (created_at DESC);
VACUUM ANALYZE payment;
SELECT indexrelid::regclass AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS boyut
FROM pg_index WHERE indrelid = 'payment'::regclass ORDER BY 1;
SELECT pg_size_pretty(pg_indexes_size('payment')) AS once;

DROP INDEX CONCURRENTLY payment_order;
DROP INDEX CONCURRENTLY payment_ref;
DROP INDEX CONCURRENTLY payment_created_desc;
SELECT pg_size_pretty(pg_indexes_size('payment')) AS sonra;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM payment WHERE order_id = 777;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM payment WHERE provider_ref = md5('777');
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM payment ORDER BY created_at DESC LIMIT 10;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM payment WHERE status = 'FAILED' AND created_at >= '2026-06-20 00:00+03';
