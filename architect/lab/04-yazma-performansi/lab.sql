\pset footer off
\echo '== 1. Commit sıklığı: 5.000 satır'
CREATE TABLE y (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, a int, b text);
CREATE PROCEDURE tek_tek(n int) LANGUAGE plpgsql AS $$ BEGIN FOR i IN 1..n LOOP INSERT INTO y (a, b) VALUES (i, 'veri'); COMMIT; END LOOP; END $$;
CREATE PROCEDURE tek_tx(n int)  LANGUAGE plpgsql AS $$ BEGIN FOR i IN 1..n LOOP INSERT INTO y (a, b) VALUES (i, 'veri'); END LOOP; END $$;
\timing on
\echo 'her satırda COMMIT'
CALL tek_tek(5000);
\echo 'her satırda COMMIT, synchronous_commit = off'
SET synchronous_commit = off;
CALL tek_tek(5000);
RESET synchronous_commit;
\echo 'tek transaction, satır satır'
CALL tek_tx(5000);
\echo 'tek INSERT ... SELECT'
INSERT INTO y (a, b) SELECT g, 'veri' FROM generate_series(1, 5000) g;
\timing off

\echo '== 2. HOT update: 200.000 satır, sadece sayaç değişiyor'
CREATE TABLE h_yok   (id int PRIMARY KEY, sayac int, d text) WITH (autovacuum_enabled = off);
CREATE TABLE h_ff100 (id int PRIMARY KEY, sayac int, d text) WITH (autovacuum_enabled = off);
CREATE TABLE h_ff50  (id int PRIMARY KEY, sayac int, d text) WITH (autovacuum_enabled = off, fillfactor = 50);
INSERT INTO h_yok   SELECT g, 0, repeat('x', 60) FROM generate_series(1, 200000) g;
INSERT INTO h_ff100 SELECT * FROM h_yok; INSERT INTO h_ff50 SELECT * FROM h_yok;
CREATE INDEX ON h_yok (sayac);
VACUUM ANALYZE h_yok; VACUUM ANALYZE h_ff100; VACUUM ANALYZE h_ff50;
CHECKPOINT;
SELECT * FROM yaz('sayaç indexli',        'UPDATE h_yok   SET sayac = sayac + 1');
CHECKPOINT;
SELECT * FROM yaz('indexsiz, ff=100',     'UPDATE h_ff100 SET sayac = sayac + 1');
CHECKPOINT;
SELECT * FROM yaz('indexsiz, ff=50',      'UPDATE h_ff50  SET sayac = sayac + 1');
SELECT pg_stat_force_next_flush();
SELECT relname, n_tup_upd AS upd, n_tup_hot_upd AS hot, round(100.0 * n_tup_hot_upd / n_tup_upd) AS hot_yuzde,
       pg_size_pretty(pg_table_size(relid)) heap, pg_size_pretty(pg_indexes_size(relid)) index
FROM pg_stat_user_tables WHERE relname LIKE 'h\_%' ORDER BY 1;

\echo '== 3. Full page image: checkpoint sonrası ilk dokunuş pahalı'
CHECKPOINT;
SELECT * FROM yaz('checkpoint sonrası', 'UPDATE orders SET note = ''a'' WHERE id % 100 = 0');
SELECT * FROM yaz('hemen ardından',     'UPDATE orders SET note = ''b'' WHERE id % 100 = 0');
SET wal_compression = lz4;
CHECKPOINT;
SELECT * FROM yaz('checkpoint sonrası + lz4', 'UPDATE orders SET note = ''c'' WHERE id % 100 = 0');
RESET wal_compression;

\echo '== 4. Toplu upsert: 100.000 satır, yarısı mevcut'
CREATE TABLE fiyat (sku int PRIMARY KEY, tutar int NOT NULL);
INSERT INTO fiyat SELECT g, 1 FROM generate_series(1, 100000) g;
CREATE TEMP TABLE gelen AS SELECT g AS sku, CASE WHEN g % 10 = 0 THEN 2 ELSE 1 END AS tutar FROM generate_series(50001, 150000) g;
ANALYZE fiyat; ANALYZE gelen;
BEGIN;
SELECT * FROM yaz('koşulsuz DO UPDATE', 'INSERT INTO fiyat SELECT * FROM gelen ON CONFLICT (sku) DO UPDATE SET tutar = excluded.tutar');
ROLLBACK;
SELECT * FROM yaz('WHERE ... IS DISTINCT FROM', 'INSERT INTO fiyat SELECT * FROM gelen ON CONFLICT (sku) DO UPDATE SET tutar = excluded.tutar WHERE fiyat.tutar IS DISTINCT FROM excluded.tutar');

\echo '== 5. Staging: logged / unlogged, 500.000 satır'
CREATE TABLE s_log (a int, b text); CREATE UNLOGGED TABLE s_unlog (a int, b text);
SELECT * FROM yaz('logged',   'INSERT INTO s_log   SELECT g, ''veri'' FROM generate_series(1, 500000) g');
SELECT * FROM yaz('unlogged', 'INSERT INTO s_unlog SELECT g, ''veri'' FROM generate_series(1, 500000) g');
DROP TABLE y, h_yok, h_ff100, h_ff50, fiyat, s_log, s_unlog; DROP PROCEDURE tek_tek, tek_tx;
VACUUM orders;
