-- Ders 07 hazırlık: ders07 şeması
\timing on
DROP SCHEMA IF EXISTS ders07 CASCADE;
CREATE SCHEMA ders07;
SET search_path = ders07, public;

-- city -> country bağımlı: İstanbul her zaman TR. Müşteri 1 siparişlerin %20'sini veriyor (çarpık dağılım).
CREATE TABLE orders (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint        NOT NULL,
    country     text          NOT NULL,
    city        text          NOT NULL,
    status      text          NOT NULL,
    import_id   int           NOT NULL,   -- her gece gelen toplu yüklemenin numarası
    email       text          NOT NULL,
    total       numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL
) WITH (autovacuum_enabled = off);        -- SADECE demo: ne zaman ANALYZE olacağına biz karar verelim

INSERT INTO orders (customer_id, country, city, status, import_id, email, total, created_at)
SELECT CASE WHEN g % 5 = 0 THEN 1 ELSE 2 + (g * 7919::bigint) % 100000 END,
       'C' || lpad((c / 10)::text, 2, '0'),          -- 20 ülke
       'city' || lpad(c::text, 3, '0'),              -- 200 şehir, her ülkede 10
       CASE WHEN g > 990000 THEN 'NEW' WHEN g % 200 = 0 THEN 'CANCELLED' ELSE 'DELIVERED' END,
       1 + (g - 1) / 50000,                          -- 20 yükleme, her biri 50.000 satır
       'User' || g || '@Example.com',
       (g % 100000) / 100.0,
       timestamptz '2026-01-01 00:00+03' + g * interval '15 seconds'
FROM (SELECT g, ((g * 7907::bigint) % 200)::int AS c FROM generate_series(1, 1000000) g) s;

-- Sipariş başına 3 kalem: 3.000.000 satır, aynı siparişin kalemleri yan yana
CREATE TABLE order_items (
    order_id bigint  NOT NULL,
    line_no  int     NOT NULL,
    sku      int     NOT NULL,
    qty      int     NOT NULL,
    PRIMARY KEY (order_id, line_no)
) WITH (autovacuum_enabled = off);

INSERT INTO order_items
SELECT o, l, 1 + (o * 31 + l * 17) % 5000, 1 + (o + l) % 4
FROM generate_series(1, 1000000) o, generate_series(1, 3) l ORDER BY o, l;

CREATE INDEX orders_import_idx   ON orders (import_id);
CREATE INDEX orders_customer_idx ON orders (customer_id);
VACUUM ANALYZE orders;
VACUUM ANALYZE order_items;

SELECT relname, reltuples::bigint, relpages, pg_size_pretty(pg_relation_size(oid)) AS boyut
FROM pg_class WHERE relnamespace = 'ders07'::regnamespace AND relkind = 'r' ORDER BY 1;
