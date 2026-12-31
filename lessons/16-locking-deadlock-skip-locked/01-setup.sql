-- Ders 16: Locking — kurulum
-- psql -h localhost -U postgres -d dersler -f 01-setup.sql
\timing on
DROP SCHEMA IF EXISTS ders16 CASCADE;
CREATE SCHEMA ders16;
SET search_path = ders16;

CREATE EXTENSION IF NOT EXISTS dblink     SCHEMA public;  -- ikinci/üçüncü "oturum"
CREATE EXTENSION IF NOT EXISTS pgrowlocks SCHEMA public;  -- satır kilitlerini görmek için

-- 1) Para transferi: deadlock klasiği
CREATE TABLE accounts (
    id      bigint PRIMARY KEY,
    owner   text   NOT NULL,
    balance numeric(14,2) NOT NULL CHECK (balance >= 0)
);
INSERT INTO accounts
SELECT g, 'musteri_' || g, 10000
FROM generate_series(1, 100000) g;

-- 2) FK kilitleri: müşteri (parent) ve sipariş (child)
CREATE TABLE customers (
    id    bigint PRIMARY KEY,
    email text   NOT NULL UNIQUE,
    name  text   NOT NULL,
    last_seen timestamptz
);
INSERT INTO customers
SELECT g, 'm' || g || '@ornek.com', 'Müşteri ' || g, now()
FROM generate_series(1, 50000) g;

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL
);
INSERT INTO orders
SELECT g, 1 + (g % 50000), round((random() * 1000)::numeric, 2),
       now() - (g % 525600) * interval '1 minute'
FROM generate_series(1, 500000) g;
CREATE INDEX orders_customer_idx ON orders(customer_id);

-- 3) İş kuyruğu: SKIP LOCKED
CREATE TABLE jobs (
    id         bigserial PRIMARY KEY,
    queue      text        NOT NULL,
    status     text        NOT NULL DEFAULT 'pending',   -- pending | running | done
    payload    jsonb       NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    locked_by  text,
    done_at    timestamptz
);
-- 200.000 iş: %90'ı tamamlanmış (gerçek kuyruklar böyle görünür), 20.000'i bekliyor
INSERT INTO jobs (queue, status, payload, created_at, done_at)
SELECT CASE WHEN g % 10 = 0 THEN 'email' ELSE 'invoice' END,
       CASE WHEN g <= 180000 THEN 'done' ELSE 'pending' END,
       jsonb_build_object('order_id', g),
       now() - (200000 - g) * interval '1 second',
       CASE WHEN g <= 180000 THEN now() END
FROM generate_series(1, 200000) g;

VACUUM ANALYZE accounts, customers, orders, jobs;

SELECT relname, n_live_tup, pg_size_pretty(pg_total_relation_size(relid)) AS boyut
FROM pg_stat_user_tables WHERE schemaname = 'ders16' ORDER BY relname;
