-- Ders 03 - B-tree index derinlemesine
-- Kurulum: ders03 şeması, 1.000.000 satırlık çok kiracılı (multi-tenant) sipariş tablosu
-- Çalıştır: psql -h localhost -U postgres -d dersler -f 01-setup.sql

DROP SCHEMA IF EXISTS ders03 CASCADE;
CREATE SCHEMA ders03;
SET search_path = ders03;

CREATE EXTENSION IF NOT EXISTS pageinspect;    -- B-tree sayfalarının içine bakmak için
CREATE EXTENSION IF NOT EXISTS pg_visibility;  -- visibility map'i görmek için

CREATE TABLE orders (
    id          bigint       PRIMARY KEY,
    tenant_id   int          NOT NULL,          -- 1000 kiracı (SaaS müşterisi)
    customer_id int          NOT NULL,          -- 200.000 son kullanıcı
    status      text         NOT NULL,
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz  NOT NULL,
    note        text                            -- heap satırını gerçekçi genişlikte tutan dolgu
);

-- created_at id ile birlikte artıyor (gerçek hayattaki gibi: yeni sipariş = yeni id).
-- tenant_id ve customer_id ise satırlara rastgele dağılmış.
INSERT INTO orders
SELECT g,
       1 + (hashint4(g)::bigint & 2147483647) % 1000,
       1 + (hashint4(g + 7)::bigint & 2147483647) % 200000,
       CASE WHEN g % 1000 = 0 THEN 'FAILED'
            WHEN g % 50   = 1 THEN 'PENDING'
            WHEN g % 12   = 0 THEN 'SHIPPED'
            ELSE 'DELIVERED' END,
       round(((hashint4(g + 13)::bigint & 2147483647) % 50000 / 100.0)::numeric, 2),
       timestamptz '2026-01-01' + g * interval '30 seconds',
       repeat(md5(g::text), 2)
FROM generate_series(1, 1000000) g;

VACUUM ANALYZE orders;

SELECT relname, relpages, reltuples::bigint, pg_size_pretty(pg_relation_size(oid)) AS size
FROM pg_class WHERE oid IN ('orders'::regclass, 'orders_pkey'::regclass);

SELECT min(created_at), max(created_at), count(DISTINCT tenant_id) AS tenants,
       count(DISTINCT customer_id) AS customers
FROM orders;
