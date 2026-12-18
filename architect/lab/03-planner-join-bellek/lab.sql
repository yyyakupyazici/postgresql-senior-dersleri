\pset footer off
\echo '== 1. Bağımlı kolonlar: planner şehir ile bölgeyi bağımsız sanır'
SELECT * FROM olc('istatistik yok', 'SELECT * FROM customer WHERE city = ''sehir8'' AND region = ''bolge0''');
CREATE STATISTICS customer_city_region (dependencies, ndistinct, mcv) ON city, region FROM customer;
ANALYZE customer;
SELECT * FROM olc('CREATE STATISTICS', 'SELECT * FROM customer WHERE city = ''sehir8'' AND region = ''bolge0''');

\echo '== 2. Join algoritması satır sayısına göre değişir'
CREATE INDEX IF NOT EXISTS orders_customer ON orders (customer_id, created_at DESC);
SET max_parallel_workers_per_gather = 0;
SELECT * FROM olc('10 müşteri',     'SELECT count(*) FROM customer c JOIN orders o ON o.customer_id = c.id WHERE c.id <= 10');
SELECT * FROM olc('50.000 müşteri', 'SELECT sum(o.total) FROM customer c JOIN orders o ON o.customer_id = c.id WHERE c.id <= 50000');
SET enable_hashjoin = off; SET enable_mergejoin = off;
SELECT * FROM olc('50.000, zorla nested loop', 'SELECT sum(o.total) FROM customer c JOIN orders o ON o.customer_id = c.id WHERE c.id <= 50000');
RESET enable_hashjoin; RESET enable_mergejoin;

\echo '== 3. work_mem: sıralama ve hash diske taşınca'
\set sirala 'SELECT id, total FROM orders ORDER BY total, id OFFSET 999999'
SET work_mem = '4MB';   SELECT * FROM olc('sort 4MB',   :'sirala');
SET work_mem = '128MB'; SELECT * FROM olc('sort 128MB', :'sirala');
\set grupla 'SELECT count(*) FROM (SELECT product_id, order_id % 50, sum(qty) FROM order_item GROUP BY 1, 2) t'
SET work_mem = '4MB';   SELECT * FROM olc('hash agg 4MB',   :'grupla');
SET work_mem = '128MB'; SELECT * FROM olc('hash agg 128MB', :'grupla');
RESET work_mem;

\echo '== 4. Çarpık veri: generic plan, büyük ve küçük tenant aynı sorguda'
CREATE INDEX orders_tenant ON orders (tenant_id);
ANALYZE orders;
PREPARE t(int) AS SELECT sum(total) FROM orders WHERE tenant_id = $1;
SET plan_cache_mode = force_custom_plan;
SELECT * FROM olc('custom, tenant 1',    'EXECUTE t(1)');
SELECT * FROM olc('custom, tenant 150',  'EXECUTE t(150)');
SET plan_cache_mode = force_generic_plan;
SELECT * FROM olc('generic, tenant 1',   'EXECUTE t(1)');
SELECT * FROM olc('generic, tenant 150', 'EXECUTE t(150)');
RESET plan_cache_mode;
DEALLOCATE t;

\echo '== 5. Paralellik'
SET max_parallel_workers_per_gather = 0; SELECT * FROM olc('0 worker', 'SELECT status, sum(total) FROM orders GROUP BY status');
SET max_parallel_workers_per_gather = 2; SELECT * FROM olc('2 worker', 'SELECT status, sum(total) FROM orders GROUP BY status');
