-- Ders 12 — kurulum: müşteriler, siparişler, kategori ağacı
-- Süre: ~40 sn (2M sipariş)
DROP SCHEMA IF EXISTS ders12 CASCADE;
CREATE SCHEMA ders12;
SET search_path = ders12;

CREATE TABLE customers (
    id         bigint PRIMARY KEY,
    name       text NOT NULL,
    region     text NOT NULL,
    segment    text NOT NULL,
    created_at timestamptz NOT NULL
);

INSERT INTO customers
SELECT g,
       'musteri-' || g,
       (ARRAY['marmara','ege','akdeniz','ic-anadolu','karadeniz','dogu','guneydogu'])[1 + g % 7],
       (ARRAY['bireysel','kobi','kurumsal'])[1 + (g % 10 = 0)::int + (g % 50 = 0)::int],
       now() - (g % 1000) * interval '1 day'
FROM generate_series(1, 100000) g;

-- Kategori ağacı: 7 seviye, 4.700 düğüm, her düğümün 4 çocuğu (recursive CTE için)
CREATE TABLE categories (
    id        int PRIMARY KEY,
    parent_id int REFERENCES categories(id),
    name      text NOT NULL
);
INSERT INTO categories VALUES (1, NULL, 'kok');
INSERT INTO categories                       -- id=g düğümünün ebeveyni (g-2)/4+1
SELECT g, (g - 2) / 4 + 1, 'kategori-' || g
FROM generate_series(2, 4700) g;
CREATE INDEX ON categories (parent_id);

CREATE TABLE orders (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    category_id int    NOT NULL REFERENCES categories(id),
    status      text   NOT NULL,
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL
);

-- 2M sipariş, müşteri başına ~20, zamana ve müşteriye dağınık
INSERT INTO orders (customer_id, category_id, status, amount, created_at)
SELECT 1 + (random() * 99999)::int,
       1 + (random() * 4699)::int,
       (ARRAY['NEW','PAID','SHIPPED','DELIVERED','CANCELLED'])[1 + (random() * 4)::int],
       round((random() * 2000 + 5)::numeric, 2),
       now() - random() * interval '365 days'
FROM generate_series(1, 2000000);

CREATE INDEX orders_customer_created_idx ON orders (customer_id, created_at DESC);
CREATE INDEX orders_created_at_idx       ON orders (created_at);

-- "Kara liste": NOT IN tuzağı için. Bilerek NULL'lanabilir kolon.
CREATE TABLE blocked_customers (customer_id bigint, reason text);
INSERT INTO blocked_customers
SELECT g * 37, 'chargeback' FROM generate_series(1, 2000) g;

VACUUM ANALYZE customers, categories, orders, blocked_customers;

SELECT relname, n_live_tup, pg_size_pretty(pg_total_relation_size(relid)) AS boyut
FROM pg_stat_user_tables WHERE schemaname = 'ders12' ORDER BY relname;
