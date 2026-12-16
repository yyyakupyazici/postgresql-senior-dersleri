-- Ders 05 - GIN, GiST, BRIN, hash
-- Kurulum: ders05 şeması; 300.000 ürün, 2 x 2.000.000 olay, 500.000 oturum
-- Çalıştır: psql -h localhost -U postgres -d dersler -f 01-setup.sql   (~1 dk)

DROP SCHEMA IF EXISTS ders05 CASCADE;
CREATE SCHEMA ders05;
CREATE EXTENSION IF NOT EXISTS pg_trgm;       -- LIKE '%abc%'
CREATE EXTENSION IF NOT EXISTS btree_gist;    -- GiST içinde int/text eşitliği
CREATE EXTENSION IF NOT EXISTS pageinspect;   -- GIN pending list'e bakmak için
SET search_path = ders05, public;
SELECT setseed(0.42);

-- 1) GIN için: JSONB özellikler + metin
CREATE TABLE product (
    id    bigint PRIMARY KEY,
    name  text   NOT NULL,
    descr text   NOT NULL,
    attrs jsonb  NOT NULL
);

INSERT INTO product
SELECT g,
       (ARRAY['Telefon','Kulaklık','Ayakkabı','Mont','Tencere','Lamba','Klavye','Çanta'])[1 + g % 8]
         || ' ' || (ARRAY['Pro','Mini','Klasik','Max','Eko'])[1 + g % 5] || ' ' || substr(md5(g::text), 1, 8),
       (ARRAY['Kablosuz','Su geçirmez','Hafif','Dayanıklı','Katlanabilir'])[1 + (random()*4)::int]
         || ' tasarım, ' || (ARRAY['hızlı kargolar','ücretsiz iade','iki yıl garanti','yerli üretim'])[1 + (random()*3)::int]
         || CASE WHEN g % 1500 = 0 THEN ', titanyum gövdeli' ELSE '' END,
       jsonb_build_object(
         'brand', 'marka' || (random()*500)::int,
         'color', (ARRAY['siyah','beyaz','mavi','kırmızı'])[1 + (random()*3)::int],
         'stock', (random()*1000)::int,
         'tags',  jsonb_build_array('t' || (random()*2000)::int, 't' || (random()*2000)::int))
FROM generate_series(1, 300000) g;

-- 2) BRIN için: aynı 2 milyon satır, biri zaman sırasıyla, diğeri karışık yazılmış
CREATE TABLE event_ordered (
    id        bigint      NOT NULL,
    device_id int         NOT NULL,
    ts        timestamptz NOT NULL,
    val       float8      NOT NULL
);
INSERT INTO event_ordered
SELECT g, (random()*5000)::int, timestamptz '2026-01-01 00:00:00+03' + g * interval '5 seconds', random()*100
FROM generate_series(1, 2000000) g;

CREATE TABLE event_shuffled AS SELECT * FROM event_ordered ORDER BY random();

-- 3) Hash için: uzun opak anahtar
CREATE TABLE session (
    token   text   NOT NULL,        -- 64 karakter
    user_id bigint NOT NULL
);
INSERT INTO session SELECT md5(g::text) || md5((g + 1)::text), g FROM generate_series(1, 500000) g;

VACUUM ANALYZE product;
VACUUM ANALYZE event_ordered;
VACUUM ANALYZE event_shuffled;
VACUUM ANALYZE session;

SELECT relname, reltuples::bigint AS satir, pg_size_pretty(pg_relation_size(oid)) AS heap
FROM pg_class WHERE relnamespace = 'ders05'::regnamespace AND relkind = 'r' ORDER BY 1;
