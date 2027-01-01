-- Ders 17 — VACUUM, autovacuum, XID wraparound: kurulum
-- Çalıştır: psql -h localhost -U postgres -d dersler -f 01-setup.sql
\timing on
CREATE EXTENSION IF NOT EXISTS pgstattuple;     -- tuple seviyesinde bloat ölçümü
CREATE EXTENSION IF NOT EXISTS pg_visibility;   -- visibility map / all-frozen bitleri
CREATE EXTENSION IF NOT EXISTS pageinspect;     -- tuple header'ı (t_infomask) okumak
CREATE EXTENSION IF NOT EXISTS pg_freespacemap; -- FSM
CREATE EXTENSION IF NOT EXISTS dblink;          -- ikinci oturum (uzun transaction simülasyonu)

DROP SCHEMA IF EXISTS ders17 CASCADE;
CREATE SCHEMA ders17;
SET search_path = ders17, public;

-- 1) Sık güncellenen OLTP tablosu. Demoyu kontrol edebilmek için autovacuum bu tabloda KAPALI.
--    (Prod'da asla böyle bırakma; 4. bölümde tekrar açıyoruz.)
CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id int         NOT NULL,
    status      text        NOT NULL,
    amount      numeric(12,2) NOT NULL,
    updated_at  timestamptz NOT NULL,
    note        text
) WITH (autovacuum_enabled = false);

INSERT INTO orders
SELECT g,
       (random() * 50000)::int,
       (ARRAY['NEW','PAID','SHIPPED','DONE'])[1 + (g % 4)],
       round((random() * 1000)::numeric, 2),
       now() - (g || ' seconds')::interval,
       repeat('x', 40)
FROM generate_series(1, 1000000) g;
CREATE INDEX orders_customer_idx ON orders (customer_id);
CREATE INDEX orders_status_idx   ON orders (status);

-- 2) Append-only olay tablosu (visibility map / index-only scan demosu için). Autovacuum KAPALI.
CREATE TABLE events (
    id         bigint PRIMARY KEY,
    device_id  int         NOT NULL,
    created_at timestamptz NOT NULL,
    payload    text
) WITH (autovacuum_enabled = false);

INSERT INTO events
SELECT g, (random() * 1000)::int, now() - (g || ' ms')::interval, md5(g::text)
FROM generate_series(1, 1000000) g;
CREATE INDEX events_device_created_idx ON events (device_id, created_at);

ANALYZE orders;
ANALYZE events;

SELECT relname, n_live_tup, n_dead_tup,
       pg_size_pretty(pg_table_size(relid))   AS tablo,
       pg_size_pretty(pg_indexes_size(relid)) AS indexler
FROM pg_stat_user_tables WHERE schemaname = 'ders17' ORDER BY relname;
