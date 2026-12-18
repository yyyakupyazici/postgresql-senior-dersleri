\pset footer off
\echo '== 1. 3M olay: düz tablo ve aylık partition'
CREATE TABLE olay_duz (id bigint NOT NULL, ts timestamptz NOT NULL, tenant_id int NOT NULL, veri text, PRIMARY KEY (id));
CREATE INDEX ON olay_duz (ts);
CREATE TABLE olay (id bigint NOT NULL, ts timestamptz NOT NULL, tenant_id int NOT NULL, veri text, PRIMARY KEY (id, ts)) PARTITION BY RANGE (ts);
CREATE INDEX ON olay (ts);
SELECT format('CREATE TABLE olay_%s PARTITION OF olay FOR VALUES FROM (%L) TO (%L)', to_char(m, 'YYYY_MM'), m, m + interval '1 month')
FROM generate_series(timestamptz '2026-01-01', '2026-12-01', '1 month') m \gexec
INSERT INTO olay_duz SELECT g, timestamptz '2026-01-01' + g * interval '10 seconds', g % 200, repeat('v', 60) FROM generate_series(1, 3000000) g;
INSERT INTO olay SELECT * FROM olay_duz;
VACUUM ANALYZE olay_duz; VACUUM ANALYZE olay;

\echo '== 2. Pruning'
SELECT * FROM olc('düz, 1 ay',             'SELECT sum(length(veri)) FROM olay_duz WHERE ts >= ''2026-03-01'' AND ts < ''2026-04-01''');
SELECT * FROM olc('partition, 1 ay',       'SELECT sum(length(veri)) FROM olay     WHERE ts >= ''2026-03-01'' AND ts < ''2026-04-01''');
\echo '-- partition key sorguda yoksa 12 index birden'
SELECT * FROM olc('düz, id = ?',           'SELECT * FROM olay_duz WHERE id = 1234567');
SELECT * FROM olc('partition, id = ?',     'SELECT * FROM olay     WHERE id = 1234567');
SELECT * FROM olc('partition, id + ts',    'SELECT * FROM olay     WHERE id = 1234567 AND ts = timestamptz ''2026-01-01'' + 1234567 * interval ''10 seconds''');

\echo '== 3. Saklama süresi: Ocak ayını silmek'
CHECKPOINT;
SELECT * FROM yaz('DELETE', 'DELETE FROM olay_duz WHERE ts < ''2026-02-01''');
SELECT pg_size_pretty(pg_table_size('olay_duz')) AS "DELETE sonrası heap (küçülmez)";
\timing on
ALTER TABLE olay DETACH PARTITION olay_2026_01 CONCURRENTLY;
\timing off
SELECT * FROM yaz('DROP PARTITION', 'DROP TABLE olay_2026_01');

\echo '== 4. 1.000 günlük partition: pruning olmazsa 1.001 kilit'
CREATE TABLE cok (ts date NOT NULL, v int) PARTITION BY RANGE (ts);
SELECT format('CREATE TABLE cok_%s PARTITION OF cok FOR VALUES FROM (%L) TO (%L)', g, date '2024-01-01' + g, date '2024-01-01' + g + 1) FROM generate_series(0, 999) g \gexec
SELECT count(*) FROM cok;
EXPLAIN (SUMMARY, COSTS OFF) SELECT * FROM cok WHERE ts = '2024-06-01';
\o /dev/null
EXPLAIN (SUMMARY, COSTS OFF, FORMAT JSON) SELECT count(*) FROM cok;
\o
BEGIN; SELECT count(*) AS satir FROM cok; SELECT count(*) AS "tam taramada tutulan kilit" FROM pg_locks WHERE pid = pg_backend_pid() AND relation::regclass::text LIKE 'cok%'; COMMIT;

\echo '== 5. Mevcut büyük tabloyu kesintisiz partition yapma'
CREATE TABLE buyuk AS SELECT * FROM olay_duz;
ALTER TABLE buyuk ALTER id SET NOT NULL, ALTER ts SET NOT NULL, ALTER tenant_id SET NOT NULL;
CREATE UNIQUE INDEX buyuk_pk ON buyuk (id, ts);
\timing on
\echo 'a) CHECK ... NOT VALID (anlık)'
ALTER TABLE buyuk ADD CONSTRAINT buyuk_aralik CHECK (ts >= '2026-01-01' AND ts < '2027-01-01') NOT VALID;
\echo 'b) VALIDATE (okuma ve yazmayı durdurmaz)'
ALTER TABLE buyuk VALIDATE CONSTRAINT buyuk_aralik;
\echo 'c) isim değiştir + ATTACH (CHECK sayesinde tarama yok)'
BEGIN;
SET LOCAL lock_timeout = '2s';
ALTER TABLE buyuk RENAME TO buyuk_2026;
CREATE TABLE buyuk (LIKE buyuk_2026) PARTITION BY RANGE (ts);
ALTER TABLE buyuk ATTACH PARTITION buyuk_2026 FOR VALUES FROM ('2026-01-01') TO ('2027-01-01');
CREATE TABLE buyuk_2027 PARTITION OF buyuk FOR VALUES FROM ('2027-01-01') TO ('2028-01-01');
COMMIT;
\timing off
SELECT tableoid::regclass AS partition, count(*) FROM buyuk GROUP BY 1;
DROP TABLE olay, olay_duz, cok, buyuk;
