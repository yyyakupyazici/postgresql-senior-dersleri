-- Ders 03 / Bölüm 4: Sık yapılan hatalar, ölçerek
SET search_path = ders03;
SET max_parallel_workers_per_gather = 0;

-- 1) Tip uyumsuzluğu: int kolonu numeric sabitle karşılaştırmak index'i devre dışı bırakır
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE customer_id = 4711.0;   -- ör. Java'da BigDecimal parametre

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT count(*) FROM orders WHERE customer_id = 4711;

-- 2) Prefix duplicate index: (tenant_id) varken (tenant_id, created_at) zaten aynı işi görür
CREATE INDEX orders_tenant ON orders (tenant_id);

SELECT a.indexrelid::regclass AS gereksiz_olabilir,
       b.indexrelid::regclass AS kapsayan,
       pg_size_pretty(pg_relation_size(a.indexrelid)) AS bosa_giden
FROM pg_index a
JOIN pg_index b
  ON a.indrelid = b.indrelid
 AND a.indexrelid <> b.indexrelid
 AND a.indnkeyatts <= b.indnkeyatts
 AND (b.indkey::int2[])[0:a.indnkeyatts - 1] = (a.indkey::int2[])[0:a.indnkeyatts - 1]
WHERE a.indrelid = 'orders'::regclass
  AND NOT a.indisunique          -- unique/PK index'ler constraint taşır, dokunma
  AND a.indpred IS NULL AND b.indpred IS NULL
  AND a.indexprs IS NULL AND b.indexprs IS NULL;

DROP INDEX orders_tenant;

-- 3) Her index yazma maliyetidir: 100.000 INSERT'in ürettiği WAL
CREATE TABLE ins_1idx (LIKE orders);
ALTER TABLE ins_1idx ADD PRIMARY KEY (id);

CREATE TABLE ins_5idx (LIKE orders);
ALTER TABLE ins_5idx ADD PRIMARY KEY (id);
CREATE INDEX ON ins_5idx (tenant_id, created_at);
CREATE INDEX ON ins_5idx (customer_id) INCLUDE (created_at, status, amount);
CREATE INDEX ON ins_5idx (status);
CREATE INDEX ON ins_5idx (created_at);

SELECT pg_current_wal_lsn() AS lsn0 \gset
INSERT INTO ins_1idx SELECT * FROM orders WHERE id <= 100000;
SELECT pg_current_wal_lsn() AS lsn1 \gset
INSERT INTO ins_5idx SELECT * FROM orders WHERE id <= 100000;
SELECT pg_current_wal_lsn() AS lsn2 \gset

SELECT pg_size_pretty(pg_wal_lsn_diff(:'lsn1', :'lsn0')) AS wal_1_index,
       pg_size_pretty(pg_wal_lsn_diff(:'lsn2', :'lsn1')) AS wal_5_index;

DROP TABLE ins_1idx, ins_5idx;

-- 4) INCLUDE'a (veya key'e) sık güncellenen kolon koymak HOT update'i öldürür
CREATE TABLE hot_demo (
    id bigint PRIMARY KEY,
    customer_id int,
    status text,
    last_seen timestamptz
) WITH (fillfactor = 90);
INSERT INTO hot_demo
SELECT g, g % 5000, 'NEW', now() FROM generate_series(1, 100000) g;
CREATE INDEX hot_demo_cov ON hot_demo (customer_id) INCLUDE (status);
VACUUM ANALYZE hot_demo;

UPDATE hot_demo SET last_seen = now() WHERE id % 10 = 0;   -- index'te olmayan kolon
UPDATE hot_demo SET status = 'PAID'  WHERE id % 10 = 5;    -- INCLUDE'daki kolon

SELECT pg_stat_force_next_flush();
SELECT pg_sleep(0.5);
SELECT n_tup_upd, n_tup_hot_upd FROM pg_stat_user_tables WHERE relname = 'hot_demo';

DROP TABLE hot_demo;
