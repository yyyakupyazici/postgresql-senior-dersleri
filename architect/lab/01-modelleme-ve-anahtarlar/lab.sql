\pset footer off
\echo '== 1. Primary key tipi: 1M satır, aynı veri, farklı anahtar'
CREATE UNLOGGED TABLE kaynak AS SELECT g::bigint AS b, gen_random_uuid() AS v4, uuid7(timestamptz '2026-01-01' + g * interval '1 ms') AS v7 FROM generate_series(1, 1000000) g;
CREATE TABLE pk_big (id bigint PRIMARY KEY, d text);
CREATE TABLE pk_v4  (id uuid   PRIMARY KEY, d text);
CREATE TABLE pk_v7  (id uuid   PRIMARY KEY, d text);
CHECKPOINT;
SELECT * FROM yaz('bigint',  'INSERT INTO pk_big SELECT b,  ''veri'' FROM kaynak');
CHECKPOINT;
SELECT * FROM yaz('uuid v4', 'INSERT INTO pk_v4  SELECT v4, ''veri'' FROM kaynak');
CHECKPOINT;
SELECT * FROM yaz('uuid v7', 'INSERT INTO pk_v7  SELECT v7, ''veri'' FROM kaynak');
SELECT t AS tablo, pg_size_pretty(pg_relation_size(t::regclass)) heap, pg_size_pretty(pg_indexes_size(t::regclass)) pk_index,
       (SELECT avg_leaf_density FROM pgstatindex(t || '_pkey')) doluluk
FROM unnest(ARRAY['pk_big','pk_v4','pk_v7']) t;
\echo '-- Dolu tabloya checkpoint sonrası 20.000 satır daha: rastgele anahtar her yere dokunur (full page image)'
CHECKPOINT;
SELECT * FROM yaz('bigint +20k',  'INSERT INTO pk_big SELECT 1000000 + g, ''veri'' FROM generate_series(1,20000) g');
CHECKPOINT;
SELECT * FROM yaz('uuid v4 +20k', 'INSERT INTO pk_v4 SELECT gen_random_uuid(), ''veri'' FROM generate_series(1,20000) g');
CHECKPOINT;
SELECT * FROM yaz('uuid v7 +20k', 'INSERT INTO pk_v7 SELECT uuid7(timestamptz ''2026-06-01'' + g * interval ''1 ms''), ''veri'' FROM generate_series(1,20000) g');

\echo '== 2. Foreign key kolonuna otomatik index AÇILMAZ: 50 ürün silmek'
CREATE TABLE p (id int PRIMARY KEY);
CREATE TABLE c (id int PRIMARY KEY, p_id int NOT NULL REFERENCES p);
INSERT INTO p SELECT generate_series(1, 10000);
INSERT INTO c SELECT g, 1 + g % 9000 FROM generate_series(1, 1000000) g;
ANALYZE p; ANALYZE c;
SELECT * FROM yaz('FK indexsiz', 'DELETE FROM p WHERE id BETWEEN 9501 AND 9550');
CREATE INDEX ON c (p_id);
SELECT * FROM yaz('FK indexli',  'DELETE FROM p WHERE id BETWEEN 9551 AND 9600');
\echo '-- Platformdaki indexsiz FK avı'
SELECT c.conrelid::regclass AS tablo, c.conname, pg_size_pretty(pg_relation_size(c.conrelid)) boyut
FROM pg_constraint c WHERE c.contype = 'f' AND c.connamespace = 'app'::regnamespace
  AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.conrelid AND i.indpred IS NULL
                  AND (i.indkey::int2[])[0:cardinality(c.conkey)-1] @> c.conkey)
ORDER BY pg_relation_size(c.conrelid) DESC;

\echo '== 3. Kolon sırası: hizalama (alignment) boşluğu, 1M satır'
CREATE TABLE dar_kotu (a bool, b bigint, c bool, d timestamptz, e smallint, f bigint);
CREATE TABLE dar_iyi  (b bigint, d timestamptz, f bigint, e smallint, a bool, c bool);
INSERT INTO dar_kotu SELECT true, g, false, now(), 1, g FROM generate_series(1, 1000000) g;
INSERT INTO dar_iyi  SELECT g, now(), g, 1, true, false FROM generate_series(1, 1000000) g;
SELECT pg_size_pretty(pg_relation_size('dar_kotu')) karisik, pg_size_pretty(pg_relation_size('dar_iyi')) genisten_dara;

\echo '== 4. Kuralı veritabanına koy'
CREATE TABLE u (a int, b int, UNIQUE (a, b));
INSERT INTO u VALUES (1, NULL), (1, NULL);
SELECT count(*) AS "UNIQUE iki NULL'a izin verdi" FROM u;
CREATE TABLE u2 (a int, b int, UNIQUE NULLS NOT DISTINCT (a, b));
\echo 'BEKLENEN hata: NULLS NOT DISTINCT (PG15+)'
INSERT INTO u2 VALUES (1, NULL), (1, NULL);
CREATE TABLE kampanya (urun int, gecerli tstzrange NOT NULL CHECK (NOT isempty(gecerli)), EXCLUDE USING gist (urun WITH =, gecerli WITH &&));
INSERT INTO kampanya VALUES (1, '[2026-01-01,2026-02-01)');
\echo 'BEKLENEN hata: çakışan kampanya'
INSERT INTO kampanya VALUES (1, '[2026-01-15,2026-03-01)');

\echo '== 5. int anahtar dolmadan haber ver'
CREATE TABLE eski (id serial PRIMARY KEY);
SELECT setval('eski_id_seq', 1900000000);
SELECT s.schemaname || '.' || s.sequencename AS sequence, t.typname AS kolon_tipi,
       round(100.0 * s.last_value / CASE t.typname WHEN 'int2' THEN 32767 WHEN 'int4' THEN 2147483647 ELSE 9223372036854775807 END, 1) AS dolu_yuzde
FROM pg_sequences s
JOIN pg_class sc ON sc.relname = s.sequencename AND sc.relnamespace = s.schemaname::regnamespace
JOIN pg_depend d ON d.objid = sc.oid AND d.deptype IN ('a','i') AND d.refobjsubid > 0
JOIN pg_attribute a ON a.attrelid = d.refobjid AND a.attnum = d.refobjsubid
JOIN pg_type t ON t.oid = a.atttypid
ORDER BY 3 DESC NULLS LAST LIMIT 3;
DROP TABLE kaynak, pk_big, pk_v4, pk_v7, c, p, dar_kotu, dar_iyi, u, u2, kampanya, eski;
