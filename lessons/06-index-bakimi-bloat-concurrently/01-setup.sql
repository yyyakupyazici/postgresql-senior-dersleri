-- Ders 06 hazırlık: ders06 şeması
\timing on
CREATE EXTENSION IF NOT EXISTS pgstattuple;
CREATE EXTENSION IF NOT EXISTS amcheck;
DROP SCHEMA IF EXISTS ders06 CASCADE;
CREATE SCHEMA ders06;
SET search_path = ders06, public;

CREATE TABLE orders (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint      NOT NULL,
    status      text        NOT NULL,
    total       numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL,
    updated_at  timestamptz NOT NULL
) WITH (autovacuum_enabled = off);   -- SADECE demo: çıktılar tekrarlanabilir olsun. Prod'da asla!

INSERT INTO orders (customer_id, status, total, created_at, updated_at)
SELECT 1 + (g * 7919::bigint) % 50000,
       (ARRAY['NEW','PAID','SHIPPED','DELIVERED','DELIVERED'])[1 + g % 5],
       (g % 100000) / 100.0,
       ts, ts
FROM (SELECT g, timestamptz '2026-01-01 00:00+03' + g * interval '15 seconds' AS ts
      FROM generate_series(1, 1000000) g) s;

CREATE INDEX orders_customer_idx         ON orders (customer_id);
CREATE INDEX orders_updated_idx          ON orders (updated_at);
VACUUM ANALYZE orders;

SELECT relname, pg_size_pretty(pg_relation_size(oid)) AS boyut
FROM pg_class WHERE relnamespace = 'ders06'::regnamespace AND relkind IN ('r','i') ORDER BY relname;
