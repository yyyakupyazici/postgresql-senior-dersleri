-- pg_stat_statements: shared_preload_libraries'te olmalı, yoksa view sorgusu hata verir.
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

CREATE TABLE customers (
    id    bigint PRIMARY KEY,
    email text   NOT NULL,
    name  text   NOT NULL
);

INSERT INTO customers
SELECT g, 'user' || g || '@example.com', 'Musteri ' || g
FROM generate_series(1, 20000) g;

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint        NOT NULL REFERENCES customers(id),
    status      text          NOT NULL,
    total       numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL
);

-- customer_id index'i bilerek YOK: pg_stat_statements ile bulacağız.
INSERT INTO orders
SELECT g,
       1 + (g::bigint * 7919) % 20000,
       (ARRAY['NEW','PAID','SHIPPED','DONE'])[1 + g % 4],
       round((10 + (g::bigint * 37) % 5000)::numeric, 2),
       now() - ((g::bigint * 13) % 525600) * interval '1 minute'
FROM generate_series(1, 200000) g;

ANALYZE customers;
ANALYZE orders;
