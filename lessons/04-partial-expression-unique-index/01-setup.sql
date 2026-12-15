-- Ders 04 - Partial, expression ve unique index'ler
-- Kurulum: ders04 şeması; 1.000.000 sipariş, 300.000 kullanıcı
-- Çalıştır: psql -h localhost -U postgres -d dersler -f 01-setup.sql

DROP SCHEMA IF EXISTS ders04 CASCADE;
CREATE SCHEMA ders04;
SET search_path = ders04;

CREATE TABLE orders (
    id          bigint        PRIMARY KEY,
    customer_id int           NOT NULL,
    status      text          NOT NULL,          -- DELIVERED ~%97, SHIPPED %2, PENDING %0,5, FAILED %0,1
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL,
    coupon_code text,                            -- satırların %1'inde dolu
    payload     jsonb         NOT NULL
);

INSERT INTO orders
SELECT g,
       1 + (hashint4(g)::bigint & 2147483647) % 100000,
       CASE WHEN g % 1000 = 7 THEN 'FAILED'
            WHEN g % 200  = 1 THEN 'PENDING'
            WHEN g % 50   = 2 THEN 'SHIPPED'
            ELSE 'DELIVERED' END,
       round(((hashint4(g + 13)::bigint & 2147483647) % 50000 / 100.0)::numeric, 2),
       timestamptz '2026-01-01 00:00:00+03' + g * interval '25 seconds',
       CASE WHEN g % 100 = 5 THEN 'KUPON' || g % 5000 END,
       jsonb_build_object('channel', (ARRAY['web','ios','android'])[1 + g % 3],
                          'trackingNo', 'TR' || lpad(g::text, 10, '0'))
FROM generate_series(1, 1000000) g;

CREATE TABLE users (
    id         bigint      PRIMARY KEY,
    email      text        NOT NULL,             -- kullanıcı nasıl yazdıysa öyle: karışık büyük/küçük harf
    full_name  text        NOT NULL,
    deleted_at timestamptz                       -- soft delete: %10 silinmiş
);

INSERT INTO users
SELECT g,
       CASE WHEN g % 3 = 0 THEN 'User' || g || '@Example.com' ELSE 'user' || g || '@example.com' END,
       'Kullanici ' || g,
       CASE WHEN g % 10 = 0 THEN timestamptz '2026-06-01' END
FROM generate_series(1, 300000) g;

VACUUM ANALYZE orders;
VACUUM ANALYZE users;

SELECT status, count(*), round(100.0 * count(*) / sum(count(*)) OVER (), 2) AS yuzde
FROM orders GROUP BY status ORDER BY 2 DESC;

SELECT relname, relpages, reltuples::bigint, pg_size_pretty(pg_relation_size(oid)) AS size
FROM pg_class WHERE oid IN ('orders'::regclass, 'users'::regclass) ORDER BY relname;
