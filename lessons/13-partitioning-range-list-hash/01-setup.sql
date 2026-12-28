-- Ders 13 — Partitioning I: kurulum (~40 sn)
-- psql -h localhost -U postgres -d dersler -f 01-setup.sql
\timing on
DROP SCHEMA IF EXISTS ders13 CASCADE;
CREATE SCHEMA ders13;
SET search_path = ders13;
SET timezone = 'UTC';   -- partition sınırlarını UTC düşünüyoruz (bkz. 2.5)

-- 1) Partition'sız referans tablo: 2026 yılı, 8 sn'de bir olay (~3,9M satır)
CREATE TABLE events_plain (
    id          bigint      NOT NULL,
    created_at  timestamptz NOT NULL,
    customer_id int         NOT NULL,
    region      text        NOT NULL,
    event_type  text        NOT NULL,
    payload     text        NOT NULL,
    PRIMARY KEY (id)
);

INSERT INTO events_plain
SELECT g,
       timestamptz '2026-01-01 00:00+00' + g * interval '8 seconds',
       1 + (random() * 99999)::int,
       (ARRAY['marmara','ege','akdeniz','ic-anadolu','karadeniz','dogu','guneydogu'])[1 + g % 7],
       (ARRAY['login','view','add_to_cart','order','payment'])[1 + (g * 7) % 5],
       md5(g::text) || md5((g + 1)::text)
FROM generate_series(1, 3942000) g;            -- 3.942.000 * 8 sn = 365 gün

CREATE INDEX events_plain_created_idx  ON events_plain (created_at);
CREATE INDEX events_plain_customer_idx ON events_plain (customer_id);

-- 2) Aynı veri, aylık RANGE partition'lı tablo
--    Dikkat: PK partition key'i (created_at) içermek ZORUNDA.
CREATE TABLE events (
    id          bigint      NOT NULL,
    created_at  timestamptz NOT NULL,
    customer_id int         NOT NULL,
    region      text        NOT NULL,
    event_type  text        NOT NULL,
    payload     text        NOT NULL,
    PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

-- Aylık partition'ları üret: events_2026_01 ... events_2027_01 (13 adet, son ay boş)
DO $$
DECLARE m date;
BEGIN
  FOR m IN SELECT generate_series(date '2026-01-01', date '2027-01-01', interval '1 month')::date LOOP
    EXECUTE format(
      'CREATE TABLE ders13.%I PARTITION OF ders13.events FOR VALUES FROM (%L) TO (%L)',
      'events_' || to_char(m, 'YYYY_MM'),
      m || ' 00:00+00',                                   -- UTC ay başı, dahil
      (m + interval '1 month')::date || ' 00:00+00');      -- bir sonraki ay başı, HARİÇ
  END LOOP;
END $$;

-- Satırlar router üzerinden doğru partition'a gider
INSERT INTO events SELECT * FROM events_plain;

-- Parent'ta açılan index = "partitioned index": her partition'da otomatik oluşur
CREATE INDEX events_created_idx  ON events (created_at);
CREATE INDEX events_customer_idx ON events (customer_id);

-- 3) LIST partition: bölgeye göre, DEFAULT partition'lı
CREATE TABLE orders_by_region (
    id          bigint  NOT NULL,
    region      text    NOT NULL,
    customer_id int     NOT NULL,
    amount      numeric(12,2) NOT NULL,
    PRIMARY KEY (id, region)
) PARTITION BY LIST (region);
CREATE TABLE orders_by_region_bati  PARTITION OF orders_by_region FOR VALUES IN ('marmara','ege');
CREATE TABLE orders_by_region_guney PARTITION OF orders_by_region FOR VALUES IN ('akdeniz','guneydogu');
CREATE TABLE orders_by_region_def   PARTITION OF orders_by_region DEFAULT;
INSERT INTO orders_by_region
SELECT g, (ARRAY['marmara','ege','akdeniz','ic-anadolu','karadeniz','dogu','guneydogu'])[1 + g % 7],
       1 + g % 100000, (g % 1000) + 0.99
FROM generate_series(1, 700000) g;

-- 4) HASH partition: customer_id'ye göre 8 parça
CREATE TABLE carts (
    customer_id int    NOT NULL,
    item_id     bigint NOT NULL,
    qty         int    NOT NULL,
    PRIMARY KEY (customer_id, item_id)
) PARTITION BY HASH (customer_id);
DO $$
BEGIN
  FOR r IN 0..7 LOOP
    EXECUTE format('CREATE TABLE ders13.carts_p%s PARTITION OF ders13.carts FOR VALUES WITH (MODULUS 8, REMAINDER %s)', r, r);
  END LOOP;
END $$;
INSERT INTO carts SELECT 1 + g % 100000, g, 1 + g % 5 FROM generate_series(1, 800000) g;

VACUUM ANALYZE events_plain, events, orders_by_region, carts;

-- Özet
SELECT c.relname, c.relkind, pg_size_pretty(pg_total_relation_size(c.oid)) AS toplam,
       c.reltuples::bigint AS satir_tahmini
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'ders13' AND c.relkind IN ('r','p') AND c.relname !~ '_p[0-9]$'
ORDER BY c.relname;
