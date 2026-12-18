\pset footer off
\set sayfa 'SELECT id, total, created_at FROM orders WHERE tenant_id = 7 AND status = ''PAID'' ORDER BY created_at DESC LIMIT 20'
\echo '== 1. Sipariş listesi ekranı: index evrimi'
SELECT * FROM olc('index yok', :'sayfa');
CREATE INDEX i1 ON orders (created_at);
SELECT * FROM olc('(created_at)', :'sayfa');
CREATE INDEX i2 ON orders (tenant_id, created_at);
SELECT * FROM olc('(tenant, created_at)', :'sayfa');
CREATE INDEX i3 ON orders (tenant_id, status, created_at DESC);
SELECT * FROM olc('(tenant, status, created_at)', :'sayfa');
CREATE INDEX i4 ON orders (tenant_id, status, created_at DESC) INCLUDE (id, total);
VACUUM orders;
SELECT * FROM olc('+ INCLUDE (id, total)', :'sayfa');
SELECT indexrelname AS index, pg_size_pretty(pg_relation_size(indexrelid)) boyut FROM pg_stat_user_indexes WHERE relname = 'orders' AND indexrelname ~ '^i\d' ORDER BY 1;
DROP INDEX i1, i3, i4;

\echo '== 2. OFFSET ve keyset: büyük tenant, 15.000. sayfa'
SELECT * FROM olc('OFFSET 0',      'SELECT id, created_at FROM orders WHERE tenant_id = 1 ORDER BY created_at DESC, id DESC LIMIT 20');
CREATE INDEX orders_liste ON orders (tenant_id, created_at DESC, id DESC);
DROP INDEX i2;
SELECT * FROM olc('OFFSET 0 (uygun index)', 'SELECT id, created_at, total FROM orders WHERE tenant_id = 1 ORDER BY created_at DESC, id DESC LIMIT 20');
SELECT * FROM olc('OFFSET 300000', 'SELECT id, created_at, total FROM orders WHERE tenant_id = 1 ORDER BY created_at DESC, id DESC LIMIT 20 OFFSET 300000');
SELECT created_at AS ts, id AS sid FROM orders WHERE tenant_id = 1 ORDER BY created_at DESC, id DESC LIMIT 1 OFFSET 299999 \gset
SELECT format('SELECT id, created_at, total FROM orders WHERE tenant_id = 1 AND (created_at, id) < (%L, %s) ORDER BY created_at DESC, id DESC LIMIT 20', :'ts', :sid) AS k \gset
SELECT * FROM olc('keyset (aynı sayfa)', :'k');

\echo '== 3. Kolonda fonksiyon: aynı gün, iki yazım'
CREATE INDEX orders_created ON orders (created_at);
SELECT * FROM olc('created_at::date = ...',   'SELECT count(*) FROM orders WHERE created_at::date = ''2026-06-01''');
SELECT * FROM olc('>= gün AND < ertesi gün', 'SELECT count(*) FROM orders WHERE created_at >= ''2026-06-01'' AND created_at < ''2026-06-02''');

\echo '== 4. Partial index: milyonda 5.000 NEW'
CREATE INDEX orders_status_full ON orders (status, created_at);
CREATE INDEX orders_new ON orders (created_at) WHERE status = 'NEW';
SELECT indexrelname AS index, pg_size_pretty(pg_relation_size(indexrelid)) boyut FROM pg_stat_user_indexes WHERE indexrelname IN ('orders_status_full', 'orders_new');
DROP INDEX orders_status_full;
SELECT * FROM olc('partial ile', 'SELECT id FROM orders WHERE status = ''NEW'' ORDER BY created_at LIMIT 100');

\echo '== 5. Grup başına son kayıt: 1.000 müşterinin son siparişi'
CREATE INDEX orders_customer ON orders (customer_id, created_at DESC);
SELECT * FROM olc('row_number()', 'SELECT * FROM (SELECT o.*, row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC) rn FROM orders o WHERE customer_id <= 1000) t WHERE rn = 1');
SELECT * FROM olc('LATERAL LIMIT 1', 'SELECT x.* FROM customer c CROSS JOIN LATERAL (SELECT * FROM orders o WHERE o.customer_id = c.id ORDER BY created_at DESC LIMIT 1) x WHERE c.id <= 1000');

\echo '== 6. count(*): kesin ve tahmini'
SELECT * FROM olc('count(*)', 'SELECT count(*) FROM orders');
SELECT * FROM olc('reltuples', 'SELECT reltuples::bigint FROM pg_class WHERE oid = ''app.orders''::regclass');
SELECT * FROM olc('1000+ var mı?', 'SELECT count(*) FROM (SELECT 1 FROM orders WHERE tenant_id = 1 LIMIT 1001) t');

\echo '== 7. NOT IN ve NULL tuzağı'
CREATE TEMP TABLE kara_liste (customer_id bigint); INSERT INTO kara_liste VALUES (1), (NULL);
SELECT (SELECT count(*) FROM customer WHERE id NOT IN (SELECT customer_id FROM kara_liste)) AS not_in,
       (SELECT count(*) FROM customer c WHERE NOT EXISTS (SELECT 1 FROM kara_liste k WHERE k.customer_id = c.id)) AS not_exists;
