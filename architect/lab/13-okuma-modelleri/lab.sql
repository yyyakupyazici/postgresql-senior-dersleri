\pset footer off
\echo '== 1. Panel sorgusu: tenant bazında günlük ciro, üç çözüm'
\set ham 'SELECT created_at::date gun, count(*), sum(total) FROM orders WHERE tenant_id = 1 AND created_at >= ''2026-11-01'' GROUP BY 1'
SELECT * FROM olc('ham tablo', :'ham');
CREATE MATERIALIZED VIEW mv_ciro AS SELECT tenant_id, created_at::date gun, count(*) adet, sum(total) ciro FROM orders GROUP BY 1, 2;
CREATE UNIQUE INDEX ON mv_ciro (tenant_id, gun);
SELECT * FROM olc('materialized view', 'SELECT * FROM mv_ciro WHERE tenant_id = 1 AND gun >= ''2026-11-01''');
CREATE TABLE ozet_ciro (tenant_id int, gun date, adet bigint NOT NULL, ciro numeric NOT NULL, PRIMARY KEY (tenant_id, gun));
INSERT INTO ozet_ciro SELECT * FROM mv_ciro;
SELECT * FROM olc('özet tablo', 'SELECT * FROM ozet_ciro WHERE tenant_id = 1 AND gun >= ''2026-11-01''');
\echo '-- Tazeleme bedeli'
SELECT * FROM yaz('REFRESH',              'REFRESH MATERIALIZED VIEW mv_ciro');
SELECT * FROM yaz('REFRESH CONCURRENTLY', 'REFRESH MATERIALIZED VIEW CONCURRENTLY mv_ciro');
SELECT * FROM yaz('sadece bugünü yeniden hesapla', $$
  INSERT INTO ozet_ciro SELECT tenant_id, created_at::date, count(*), sum(total) FROM orders
  WHERE created_at >= (SELECT max(created_at)::date FROM orders) GROUP BY 1, 2
  ON CONFLICT (tenant_id, gun) DO UPDATE SET adet = excluded.adet, ciro = excluded.ciro$$);

\echo '== 2. JSONB mi kolon mu? 300.000 ürün'
CREATE TABLE j_json  (id int PRIMARY KEY, d jsonb);
CREATE TABLE j_kolon (id int PRIMARY KEY, marka text, renk text, stok int, fiyat numeric);
INSERT INTO j_kolon SELECT g, 'marka' || g % 500, 'renk' || g % 10, g % 1000, g % 900 FROM generate_series(1, 300000) g;
INSERT INTO j_json SELECT id, jsonb_build_object('marka', marka, 'renk', renk, 'stok', stok, 'fiyat', fiyat) FROM j_kolon;
VACUUM ANALYZE j_json; VACUUM ANALYZE j_kolon;
SELECT pg_size_pretty(pg_relation_size('j_json')) AS jsonb, pg_size_pretty(pg_relation_size('j_kolon')) AS kolon;
SELECT * FROM olc('jsonb: stok > 990', 'SELECT * FROM j_json WHERE (d->>''stok'')::int > 990');
SELECT * FROM olc('kolon: stok > 990', 'SELECT * FROM j_kolon WHERE stok > 990');
\echo '-- Büyük JSONB içindeki tek alanı güncellemek (belge ~40 kB, 2.000 satır)'
CREATE TABLE j_buyuk (id int PRIMARY KEY, sayac int DEFAULT 0, d jsonb);
INSERT INTO j_buyuk (id, d) SELECT g, jsonb_build_object('sayac', 0, 'govde', (SELECT string_agg(md5(g::text || x), '') FROM generate_series(1, 1250) x)) FROM generate_series(1, 2000) g;
CHECKPOINT;
SELECT * FROM yaz('jsonb_set(d, sayac)', 'UPDATE j_buyuk SET d = jsonb_set(d, ''{sayac}'', ''1'')');
CHECKPOINT;
SELECT * FROM yaz('ayrı kolon',          'UPDATE j_buyuk SET sayac = 1');
DROP TABLE j_json, j_kolon, j_buyuk, ozet_ciro; DROP MATERIALIZED VIEW mv_ciro;
