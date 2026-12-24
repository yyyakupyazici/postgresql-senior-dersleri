-- Ders 11 — View ve materialized view performansı: kurulum
-- 100.000 müşteri, 2.000.000 sipariş (son 365 gün), customer_id ve created_at index'li.
DROP SCHEMA IF EXISTS ders11 CASCADE;
CREATE SCHEMA ders11;
SET search_path = ders11;

CREATE TABLE customers (
    id         bigint PRIMARY KEY,
    name       text NOT NULL,
    region     text NOT NULL,
    segment    text NOT NULL
);

INSERT INTO customers
SELECT g,
       'Musteri ' || g,
       (ARRAY['Marmara','Ege','Akdeniz','Ic Anadolu','Karadeniz','Dogu','Guneydogu'])[1 + g % 7],
       (ARRAY['bireysel','kobi','kurumsal'])[1 + (g % 10 = 0)::int + (g % 50 = 0)::int]
FROM generate_series(1, 100000) g;

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    status      text   NOT NULL,
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL
);

-- Tarih 2026-12-24'e sabit: çıktılar her gün aynı çıksın.
INSERT INTO orders
SELECT g,
       1 + (g::bigint * 7919) % 100000,                        -- müşteriler tabloya dağınık
       CASE WHEN g % 20 = 0 THEN 'CANCELLED' WHEN g % 5 = 0 THEN 'NEW' ELSE 'PAID' END,
       round((10 + (g::bigint * 31) % 4990)::numeric + (g % 100) / 100.0, 2),
       timestamptz '2026-12-24 00:00+03' - (g % 525600) * interval '1 minute' - (g % 7) * interval '1 second'
FROM generate_series(1, 2000000) g;

CREATE INDEX orders_customer_id_idx ON orders (customer_id);
CREATE INDEX orders_created_at_idx  ON orders (created_at);
VACUUM (ANALYZE) customers, orders;

SELECT relname, pg_size_pretty(pg_total_relation_size(oid)) AS boyut, reltuples::bigint AS satir
FROM pg_class WHERE relnamespace = 'ders11'::regnamespace AND relkind = 'r' ORDER BY 1;
