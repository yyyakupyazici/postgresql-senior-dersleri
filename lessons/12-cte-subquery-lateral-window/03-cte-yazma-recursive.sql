-- Ders 12 — 3. Veri değiştiren CTE'ler ve recursive CTE
SET search_path = ders12;
\pset pager off

\echo '=== W1: veri değiştiren CTE: aynı snapshot, birbirinin değişikliğini görmez ==='
BEGIN;
CREATE TEMP TABLE wallet (id int PRIMARY KEY, balance int) ON COMMIT DROP;
INSERT INTO wallet VALUES (1, 100);
WITH upd AS (
    UPDATE wallet SET balance = balance - 30 WHERE id = 1 RETURNING balance
)
SELECT (SELECT balance FROM wallet WHERE id = 1) AS tablodan_okunan,
       (SELECT balance FROM upd)                 AS returning_ile;
SELECT balance AS statement_bittikten_sonra FROM wallet WHERE id = 1;
ROLLBACK;

\echo '=== W2: tek statement ile arşive taşıma (DELETE ... RETURNING -> INSERT) ==='
BEGIN;
CREATE TABLE orders_archive (LIKE orders);
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
WITH moved AS (
    DELETE FROM orders
    WHERE id IN (SELECT id FROM orders
                 WHERE status = 'CANCELLED' AND created_at < now() - interval '360 days'
                 ORDER BY id LIMIT 1000)
    RETURNING *
)
INSERT INTO orders_archive SELECT * FROM moved;
SELECT count(*) AS arsivlenen FROM orders_archive;
ROLLBACK;

\echo '=== R1: recursive CTE: bir kategorinin tüm alt ağacı ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH RECURSIVE tree AS (
    SELECT id, parent_id, 1 AS depth
    FROM categories WHERE id = 3
  UNION ALL
    SELECT c.id, c.parent_id, t.depth + 1
    FROM categories c JOIN tree t ON c.parent_id = t.id
)
SELECT depth, count(*) FROM tree GROUP BY depth ORDER BY depth;

WITH RECURSIVE tree AS (
    SELECT id, parent_id, 1 AS depth FROM categories WHERE id = 3
  UNION ALL
    SELECT c.id, c.parent_id, t.depth + 1
    FROM categories c JOIN tree t ON c.parent_id = t.id
)
SELECT depth, count(*) FROM tree GROUP BY depth ORDER BY depth;

\echo '=== R2: alt ağaçtaki son 30 günlük ciro (recursive + join) ==='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH RECURSIVE tree AS (
    SELECT id FROM categories WHERE id = 3
  UNION ALL
    SELECT c.id FROM categories c JOIN tree t ON c.parent_id = t.id
)
SELECT sum(o.amount)
FROM orders o
WHERE o.category_id IN (SELECT id FROM tree)
  AND o.created_at > now() - interval '30 days';

\echo '=== R3: döngü (cycle) koruması: CYCLE cümlesi (PG14+) ==='
BEGIN;
UPDATE categories SET parent_id = 10 WHERE id = 3;   -- 10'un ebeveyni 3: 3 -> 10 -> 3 döngüsü (bozuk veri)
SET LOCAL statement_timeout = '2s';
-- Korumasız sorgu sonsuza kadar döner; statement_timeout keser:
SAVEPOINT s;
WITH RECURSIVE up AS (
    SELECT id, parent_id FROM categories WHERE id = 3
  UNION ALL
    SELECT c.id, c.parent_id FROM categories c JOIN up ON c.id = up.parent_id
)
SELECT count(*) FROM up;
ROLLBACK TO s;
-- CYCLE ile: döngüye girince durur ve hangi satırda olduğunu işaretler
WITH RECURSIVE up AS (
    SELECT id, parent_id FROM categories WHERE id = 3
  UNION ALL
    SELECT c.id, c.parent_id FROM categories c JOIN up ON c.id = up.parent_id
) CYCLE id SET is_cycle USING path
SELECT id, parent_id, is_cycle, path FROM up;
ROLLBACK;

-- W2 ROLLBACK edilse de sayfaların all-visible bitini temizledi; sonraki bölümler için visibility map'i tazele
VACUUM orders;
