-- Ders 09 hazırlık: ders09 şeması (~1 dk)
\timing on
DROP SCHEMA IF EXISTS ders09 CASCADE;
CREATE SCHEMA ders09;
SET search_path = ders09, public;

-- 100.000 müşteri
CREATE TABLE customers (
    id         bigint PRIMARY KEY,
    email      text   NOT NULL,
    name       text   NOT NULL,
    city       text   NOT NULL
);
INSERT INTO customers
SELECT g, 'Musteri' || g || '@Ornek.com', 'Musteri ' || g, 'city' || g % 81
FROM generate_series(1, 100000) g;
CREATE UNIQUE INDEX customers_email_uq ON customers (email);

-- 1.000.000 sipariş: müşteri başına 10, tabloya dağınık.
-- created_at saniye hassasiyetinde ve her değer İKİ satırda tekrar ediyor (sıralamada eşitlik = keyset tuzağı).
-- details ~200 bayt: "SELECT *" ile taşınan gereksiz yük.
CREATE TABLE orders (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint        NOT NULL REFERENCES customers,
    status      text          NOT NULL,
    total       numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL,
    details     text          NOT NULL
);
INSERT INTO orders (customer_id, status, total, created_at, details)
SELECT 1 + (g * 7919::bigint) % 100000,
       CASE WHEN g % 1000 = 0 THEN 'FAILED' WHEN g % 10 = 0 THEN 'NEW' ELSE 'DONE' END,
       (g % 100000) / 100.0,
       timestamptz '2026-01-01 00:00+03' + (g / 2) * interval '30 seconds',
       repeat(md5(g::text), 6)
FROM generate_series(1, 1000000) g;

CREATE INDEX orders_created_id_idx ON orders (created_at DESC, id DESC);          -- liste ekranı / keyset
CREATE INDEX orders_customer_idx   ON orders (customer_id, created_at DESC)
       INCLUDE (status, total);                                                  -- müşteri sipariş listesi
CREATE INDEX orders_status_idx     ON orders (status) WHERE status <> 'DONE';     -- Ders 04: partial

VACUUM (ANALYZE) customers, orders;

SELECT relname, reltuples::bigint AS satir, pg_size_pretty(pg_table_size(oid)) AS boyut
FROM pg_class WHERE relnamespace = 'ders09'::regnamespace AND relkind = 'r' ORDER BY relname;
