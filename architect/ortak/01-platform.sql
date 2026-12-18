-- Sipariş platformu: çok kiracılı (tenant), 1 milyon sipariş, 2,5 milyon kalem
CREATE SCHEMA app;
ALTER DATABASE platform SET search_path = app, lab, public;
SET search_path = app, lab, public;
SELECT setseed(0.42) \g /dev/null

CREATE TABLE tenant (
    id   int  PRIMARY KEY,
    name text NOT NULL UNIQUE,
    plan text NOT NULL CHECK (plan IN ('free', 'pro', 'enterprise')));
CREATE TABLE customer (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id  int  NOT NULL REFERENCES tenant,
    email      text NOT NULL,
    city       text NOT NULL,
    region     text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (tenant_id, email));
CREATE TABLE product (
    id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sku       text NOT NULL UNIQUE,
    name      text NOT NULL,
    price     numeric(12,2) NOT NULL CHECK (price >= 0),
    stock     int NOT NULL CHECK (stock >= 0));
CREATE TABLE orders (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customer,
    created_at  timestamptz NOT NULL,
    updated_at  timestamptz NOT NULL,
    tenant_id   int  NOT NULL REFERENCES tenant,
    status      text NOT NULL CHECK (status IN ('NEW','PAID','SHIPPED','DELIVERED','CANCELLED')),
    total       numeric(12,2) NOT NULL,
    note        text);
CREATE TABLE order_item (
    order_id   bigint NOT NULL REFERENCES orders ON DELETE CASCADE,
    line_no    int    NOT NULL,
    product_id bigint NOT NULL REFERENCES product,
    qty        int    NOT NULL CHECK (qty > 0),
    price      numeric(12,2) NOT NULL,
    PRIMARY KEY (order_id, line_no));

INSERT INTO tenant SELECT g, 'tenant-' || g, CASE WHEN g = 1 THEN 'enterprise' WHEN g <= 20 THEN 'pro' ELSE 'free' END FROM generate_series(1, 200) g;
-- şehir → bölge bağımlılığı bilerek var (modül 03)
INSERT INTO customer (tenant_id, email, city, region, created_at)
SELECT CASE WHEN g % 10 < 4 THEN 1 ELSE 1 + g % 200 END, 'u' || g || '@ornek.test', 'sehir' || g % 80, 'bolge' || (g % 80) % 8,
       timestamptz '2025-01-01 00:00+03' + g * interval '5 min'
FROM generate_series(1, 100000) g;
INSERT INTO product (sku, name, price, stock)
SELECT 'SKU-' || lpad(g::text, 6, '0'), 'Ürün ' || g, round((10 + random() * 990)::numeric, 2), 1000 FROM generate_series(1, 20000) g;
-- tenant 1 siparişlerin ~%40'ı: gerçek hayattaki "büyük müşteri" çarpıklığı
INSERT INTO orders (customer_id, created_at, updated_at, tenant_id, status, total, note)
SELECT c.id, s.ts, s.ts, c.tenant_id,
       CASE WHEN s.g > 995000 THEN 'NEW' WHEN s.r < 0.03 THEN 'CANCELLED' WHEN s.r < 0.10 THEN 'PAID' WHEN s.r < 0.20 THEN 'SHIPPED' ELSE 'DELIVERED' END,
       round((20 + random() * 2000)::numeric, 2), repeat('x', 40)
FROM (SELECT g, random() r, 1 + floor(random() * 100000)::bigint cid, timestamptz '2025-12-18 00:00+03' + g * interval '31 seconds' ts
      FROM generate_series(1, 1000000) g) s JOIN customer c ON c.id = s.cid ORDER BY s.g;
INSERT INTO order_item
SELECT o.id, l, 1 + floor(random() * 20000)::bigint, 1 + (o.id % 3)::int, 100 FROM orders o, LATERAL generate_series(1, 1 + (o.id % 4)::int) l;
VACUUM ANALYZE;
