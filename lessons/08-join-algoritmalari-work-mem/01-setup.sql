-- Ders 08 hazırlık: ders08 şeması (~1 dk)
\timing on
DROP SCHEMA IF EXISTS ders08 CASCADE;
CREATE SCHEMA ders08;
SET search_path = ders08, public;

-- 200.000 müşteri
CREATE TABLE customers (
    id      bigint PRIMARY KEY,
    name    text   NOT NULL,
    segment text   NOT NULL,          -- %1 VIP, %99 STD
    city    text   NOT NULL
);
INSERT INTO customers
SELECT g, 'Musteri ' || g, CASE WHEN g % 100 = 0 THEN 'VIP' ELSE 'STD' END, 'city' || g % 81
FROM generate_series(1, 200000) g;

-- 2.000.000 sipariş; müşteriler tabloya dağınık (korelasyon ~0), müşteri başına 10 sipariş
CREATE TABLE orders (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint        NOT NULL,
    total       numeric(12,2) NOT NULL,
    note        text          NOT NULL,   -- satırı gerçekçi genişlikte yapsın
    created_at  timestamptz   NOT NULL
);
INSERT INTO orders (customer_id, total, note, created_at)
SELECT 1 + (g * 7919::bigint) % 200000, (g % 100000) / 100.0, repeat('x', 60) || g,
       timestamptz '2026-01-01 00:00+03' + g * interval '10 seconds'
FROM generate_series(1, 2000000) g;

-- Siparişlerin %95'inin ödemesi var: 1.900.000 satır. order_id'de BİLEREK index yok.
CREATE TABLE payments (
    id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id bigint        NOT NULL,
    amount   numeric(12,2) NOT NULL
);
INSERT INTO payments (order_id, amount)
SELECT id, total FROM orders WHERE id % 20 <> 0;

CREATE INDEX orders_customer_idx ON orders (customer_id);
CREATE INDEX orders_created_idx  ON orders (created_at);

VACUUM (ANALYZE) customers, orders, payments;

SELECT relname, reltuples::bigint AS satir, pg_size_pretty(pg_table_size(oid)) AS boyut
FROM pg_class WHERE relnamespace = 'ders08'::regnamespace AND relkind = 'r' ORDER BY relname;
