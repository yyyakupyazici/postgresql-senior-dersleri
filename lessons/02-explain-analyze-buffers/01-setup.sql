-- Ders 02 kurulum: müşteriler + 1M sipariş (status kolonu bilerek çarpık dağılımlı)
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS customers;

CREATE TABLE customers (
    id         bigint PRIMARY KEY,
    email      text   NOT NULL,
    country    text   NOT NULL,
    created_at timestamptz NOT NULL
);

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    status      text   NOT NULL,          -- DELIVERED %90, SHIPPED %8, PENDING %1.9, FAILED %0.1
    amount      numeric(10,2) NOT NULL,
    created_at  timestamptz NOT NULL,
    note        text
);

INSERT INTO customers
SELECT g,
       'user' || g || '@example.com',
       (ARRAY['TR','DE','NL','US','GB'])[1 + (g % 5)],
       now() - (g % 1000) * interval '1 day'
FROM generate_series(1, 100000) g;

INSERT INTO orders
SELECT g,
       1 + (hashint4(g)::bigint & 2147483647) % 100000,          -- müşterilere rastgele dağıt
       CASE WHEN g % 1000 = 0 THEN 'FAILED'
            WHEN g % 50   = 1 THEN 'PENDING'
            WHEN g % 12   = 0 THEN 'SHIPPED'
            ELSE 'DELIVERED' END,
       round((random() * 500)::numeric, 2),
       timestamptz '2026-01-01' + g * interval '25 seconds',      -- created_at, id ile korele
       repeat('x', 40)
FROM generate_series(1, 1000000) g;

CREATE INDEX orders_customer_id_idx ON orders (customer_id);
CREATE INDEX orders_created_at_idx  ON orders (created_at);
CREATE INDEX orders_status_idx      ON orders (status);

VACUUM ANALYZE customers;
VACUUM ANALYZE orders;

SELECT relname, relpages, reltuples::bigint,
       pg_size_pretty(pg_relation_size(oid)) AS size
FROM pg_class WHERE relname IN ('customers','orders') ORDER BY 1;
