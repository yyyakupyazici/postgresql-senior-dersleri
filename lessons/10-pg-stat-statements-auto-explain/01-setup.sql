-- Ders 10 — pg_stat_statements ve auto_explain ile yavaş sorgu avı
-- Kurulum: ~1 dk. Ön koşul: shared_preload_libraries = 'pg_stat_statements' (docker-compose.yml bunu açıyor)
\timing off
SHOW shared_preload_libraries;          -- pg_stat_statements burada yoksa extension view'ı HATA verir

CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

DROP SCHEMA IF EXISTS ders10 CASCADE;
CREATE SCHEMA ders10;
SET search_path = ders10;

CREATE TABLE customers (
    id         bigint PRIMARY KEY,
    email      text   NOT NULL,
    name       text   NOT NULL,
    city       text   NOT NULL,
    created_at timestamptz NOT NULL
);

INSERT INTO customers
SELECT g,
       'user' || g || '@example.com',
       'Musteri ' || g,
       (ARRAY['Istanbul','Ankara','Izmir','Bursa','Antalya'])[1 + g % 5],
       now() - (g % 1000) * interval '1 day'
FROM generate_series(1, 100000) g;

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint      NOT NULL REFERENCES customers(id),
    status      text        NOT NULL,
    total       numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL,
    note        text
);

-- 1.000.000 sipariş, müşteri başına ~10, tabloya dağınık.
-- DİKKAT: customer_id üzerinde index YOK. Prod'daki "unutulmuş FK index'i" rolünde.
INSERT INTO orders
SELECT g,
       1 + (g::bigint * 7919) % 100000,
       (ARRAY['NEW','PAID','SHIPPED','DONE','DONE','DONE','DONE','CANCELLED'])[1 + g % 8],
       round((10 + (g::bigint * 37) % 5000)::numeric, 2),
       now() - ((g::bigint * 13) % 525600) * interval '1 minute',
       repeat('x', 40)
FROM generate_series(1, 1000000) g;

CREATE INDEX orders_created_at_idx ON orders (created_at);

VACUUM (ANALYZE) customers, orders;

SELECT relname, n_live_tup, pg_size_pretty(pg_total_relation_size(relid)) AS boyut
FROM pg_stat_user_tables WHERE schemaname = 'ders10' ORDER BY relname;
