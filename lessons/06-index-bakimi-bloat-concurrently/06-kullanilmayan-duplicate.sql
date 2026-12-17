-- Kullanılmayan ve duplicate/prefix index tespiti
SET search_path = ders06, public;
-- Tipik "yıllar içinde birikmiş" index'ler
CREATE INDEX orders_customer_idx2        ON orders (customer_id);              -- birebir kopya
CREATE INDEX orders_customer_created_idx ON orders (customer_id, created_at);  -- customer_idx'i kapsar
CREATE INDEX orders_status_idx           ON orders (status);                   -- kimse kullanmıyor
CREATE UNIQUE INDEX orders_id_status_uq  ON orders (id, status);               -- UNIQUE: idx_scan=0 olsa da dikkat
ANALYZE orders;

SELECT pg_stat_reset();
-- Uygulama trafiği
SELECT count(*) FROM orders WHERE customer_id = 42;
SELECT id FROM orders WHERE customer_id = 43 ORDER BY created_at DESC LIMIT 5;
SELECT total FROM orders WHERE id = 500000;
SELECT count(*) FROM orders WHERE updated_at > timestamptz '2026-06-27 00:00+03' - interval '5 minutes';
SELECT pg_stat_force_next_flush();

\echo '--- A) Kullanım (önce istatistiğin ne zamandan beri toplandığına bak!)'
SELECT stats_reset FROM pg_stat_database WHERE datname = current_database();
SELECT s.indexrelname AS index, s.idx_scan, s.last_idx_scan::timestamp(0),
       pg_size_pretty(pg_relation_size(s.indexrelid)) AS boyut,
       i.indisunique AS uniq,
       EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conindid = s.indexrelid) AS constraint_var
FROM pg_stat_user_indexes s JOIN pg_index i USING (indexrelid)
WHERE s.schemaname = 'ders06'
ORDER BY s.idx_scan, pg_relation_size(s.indexrelid) DESC;

\echo '--- A2) PK neden 0? Planner aynı maliyetteki başka bir indexi seçmiş'
EXPLAIN SELECT total FROM orders WHERE id = 500000;

\echo '--- A3) idx_scan > 0 da kanıt değil: sadece EXPLAIN (sorgu hiç çalışmıyor) sayacı artırabilir'
SELECT idx_scan FROM pg_stat_user_indexes WHERE indexrelid = 'orders_updated_idx'::regclass;
EXPLAIN (COSTS OFF) SELECT count(*) FROM orders WHERE updated_at > timestamptz '2026-12-31';
SELECT pg_stat_force_next_flush();
SELECT idx_scan FROM pg_stat_user_indexes WHERE indexrelid = 'orders_updated_idx'::regclass;

\echo '--- B) Birebir kopyalar'
SELECT indrelid::regclass AS tablo, array_agg(indexrelid::regclass ORDER BY indexrelid) AS kopyalar,
       pg_size_pretty(sum(pg_relation_size(indexrelid))) AS toplam
FROM pg_index
WHERE indrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'ders06'::regnamespace)
GROUP BY indrelid, indkey::text, indclass::text, indcollation::text, indoption::text,
         indisunique, coalesce(pg_get_expr(indexprs, indrelid), ''), coalesce(pg_get_expr(indpred, indrelid), '')
HAVING count(*) > 1;

\echo '--- C) Prefix: a, b nin baş kısmı mı?'
WITH ix AS (
  SELECT i.*, (SELECT array_agg(k ORDER BY o)
               FROM unnest(i.indkey::int2[], i.indclass::oid[], i.indoption::int2[])
                    WITH ORDINALITY u(a, c, p, o), LATERAL (SELECT a || ':' || c || ':' || p AS k) x
               WHERE o <= i.indnkeyatts) AS keys
  FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid JOIN pg_am am ON am.oid = c.relam
  WHERE am.amname = 'btree' AND i.indexprs IS NULL AND i.indpred IS NULL AND i.indisvalid
    AND c.relnamespace = 'ders06'::regnamespace)
SELECT a.indexrelid::regclass AS gereksiz_olabilir, b.indexrelid::regclass AS kapsayan,
       pg_size_pretty(pg_relation_size(a.indexrelid)) AS kazanc
FROM ix a JOIN ix b ON a.indrelid = b.indrelid AND a.indexrelid <> b.indexrelid
 AND cardinality(a.keys) < cardinality(b.keys)
 AND b.keys[1:cardinality(a.keys)] = a.keys
WHERE NOT a.indisunique AND a.indnatts = a.indnkeyatts ORDER BY 1;

\echo '--- D) Gereksiz index yazmaya ne yapar? 50.000 INSERT'
\o /dev/null
CHECKPOINT;
\o
\timing on
EXPLAIN (ANALYZE, WAL, COSTS OFF, TIMING OFF) INSERT INTO orders (customer_id,status,total,created_at,updated_at)
SELECT (g * 7919::bigint) % 50000, 'NEW', 10, now(), now() FROM generate_series(1,50000) g;
\timing off
DROP INDEX CONCURRENTLY orders_customer_idx2;
DROP INDEX CONCURRENTLY orders_customer_idx;
DROP INDEX CONCURRENTLY orders_status_idx;
DROP INDEX CONCURRENTLY orders_id_status_uq;
CHECKPOINT;
\timing on
EXPLAIN (ANALYZE, WAL, COSTS OFF, TIMING OFF) INSERT INTO orders (customer_id,status,total,created_at,updated_at)
SELECT (g * 7919::bigint) % 50000, 'NEW', 10, now(), now() FROM generate_series(1,50000) g;
\timing off

\echo '--- E) Silmeden önce prova: transaction içinde DROP + EXPLAIN + ROLLBACK (tabloyu kilitler: kısa tut, staging tercih et)'
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM orders WHERE customer_id = 42;
BEGIN;
SET LOCAL lock_timeout = '1s';
DROP INDEX orders_customer_created_idx;
EXPLAIN SELECT count(*) FROM orders WHERE customer_id = 42;
ROLLBACK;
