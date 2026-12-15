-- Ders 04 / 04 - Unique index'ler: partial, expression, NULL, ON CONFLICT
SET search_path = ders04;
\set ON_ERROR_STOP off

\echo '=== A) Büyük/küçük harf duyarsız + soft delete: ikisi tek index''te'
CREATE UNIQUE INDEX users_email_active_uq ON users (lower(email)) WHERE deleted_at IS NULL;
INSERT INTO users VALUES (900001, 'USER1@example.com', 'Kopya', NULL);       -- user1 aktif: hata
INSERT INTO users VALUES (900002, 'user10@example.com', 'Yeniden gelen', NULL); -- user10 silinmiş: olur
SELECT id, email, deleted_at FROM users WHERE lower(email) = 'user10@example.com' ORDER BY id;
\echo '--- aynı index login sorgusunu da karşılar'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id FROM users WHERE lower(email) = 'user4711@example.com' AND deleted_at IS NULL;
\echo '--- deleted_at koşulu unutulursa kullanılamaz'
EXPLAIN (COSTS OFF) SELECT id FROM users WHERE lower(email) = 'user4711@example.com';
\echo '--- silinmiş kullanıcıyı "geri al" artık hata verebilir'
UPDATE users SET deleted_at = NULL WHERE id = 10;

\echo '=== B) İş kuralı: müşteri başına tek aktif abonelik'
CREATE TABLE subscription (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id int NOT NULL, plan text NOT NULL, status text NOT NULL);
CREATE UNIQUE INDEX subscription_one_active ON subscription (customer_id) WHERE status = 'ACTIVE';
INSERT INTO subscription (customer_id, plan, status) VALUES (1,'BASIC','CANCELLED'),(1,'PRO','CANCELLED'),(1,'PRO','ACTIVE');
INSERT INTO subscription (customer_id, plan, status) VALUES (1,'BASIC','ACTIVE');

\echo '=== C) ON CONFLICT partial index ile: predicate''i yazmak zorundasın'
INSERT INTO subscription (customer_id, plan, status) VALUES (1,'TEAM','ACTIVE')
ON CONFLICT (customer_id) DO UPDATE SET plan = EXCLUDED.plan;
INSERT INTO subscription (customer_id, plan, status) VALUES (1,'TEAM','ACTIVE')
ON CONFLICT (customer_id) WHERE status = 'ACTIVE' DO UPDATE SET plan = EXCLUDED.plan
RETURNING id, plan;

\echo '=== D) NULL''lar eşit değildir'
CREATE TABLE price (product_id int NOT NULL, region text, amount int NOT NULL);   -- region NULL = varsayılan fiyat
CREATE UNIQUE INDEX price_uq ON price (product_id, region);
INSERT INTO price VALUES (1, NULL, 100);
INSERT INTO price VALUES (1, NULL, 200);      -- hata beklersin, kabul edilir
SELECT * FROM price;
TRUNCATE price; DROP INDEX price_uq;
CREATE UNIQUE INDEX price_uq ON price (product_id, region) NULLS NOT DISTINCT;   -- PG15+
INSERT INTO price VALUES (1, NULL, 100);
INSERT INTO price VALUES (1, NULL, 200);

\echo '=== E) ON CONFLICT DO NOTHING mı, hatayı yakalamak mı: ölü satır maliyeti'
CREATE TABLE inbox_a (event_id int PRIMARY KEY) WITH (autovacuum_enabled = off);
CREATE TABLE inbox_b (event_id int PRIMARY KEY) WITH (autovacuum_enabled = off);
INSERT INTO inbox_a VALUES (1); INSERT INTO inbox_b VALUES (1);
DO $$ BEGIN
  FOR i IN 1..10000 LOOP
    BEGIN INSERT INTO inbox_a VALUES (1); EXCEPTION WHEN unique_violation THEN NULL; END;
  END LOOP;
END $$;
DO $$ BEGIN
  FOR i IN 1..10000 LOOP INSERT INTO inbox_b VALUES (1) ON CONFLICT DO NOTHING; END LOOP;
END $$;
SELECT pg_stat_force_next_flush();
SELECT relname, n_live_tup, n_dead_tup, pg_relation_size(relid) AS heap_bytes
FROM pg_stat_user_tables WHERE relname IN ('inbox_a','inbox_b') ORDER BY 1;

\echo '=== F) Kilitsiz UNIQUE constraint: önce CONCURRENTLY index, sonra USING INDEX'
CREATE UNIQUE INDEX CONCURRENTLY orders_id_customer_uq ON orders (customer_id, id);
ALTER TABLE orders ADD CONSTRAINT orders_customer_id_uq UNIQUE USING INDEX orders_id_customer_uq;
\echo '--- partial index constraint olamaz'
ALTER TABLE users ADD CONSTRAINT users_email_uq UNIQUE USING INDEX users_email_active_uq;
ALTER TABLE orders DROP CONSTRAINT orders_customer_id_uq;
\echo '--- duplicate veri varken CONCURRENTLY: INVALID index kalır'
CREATE TABLE dup (v int); INSERT INTO dup VALUES (1),(1),(2);
CREATE UNIQUE INDEX CONCURRENTLY dup_uq ON dup (v);
SELECT indexrelid::regclass, indisvalid, indisready FROM pg_index WHERE indrelid = 'dup'::regclass;

\echo '=== G) ON CONFLICT predicate''i parametre olursa: 5 kez çalışır, 6.''da patlar'
PREPARE oc(int, text, text) AS
INSERT INTO subscription (customer_id, plan, status) VALUES ($1, $2, $3)
ON CONFLICT (customer_id) WHERE status = $3 DO UPDATE SET plan = EXCLUDED.plan;
EXECUTE oc(5, 'P1', 'ACTIVE');
EXECUTE oc(5, 'P2', 'ACTIVE');
EXECUTE oc(5, 'P3', 'ACTIVE');
EXECUTE oc(5, 'P4', 'ACTIVE');
EXECUTE oc(5, 'P5', 'ACTIVE');
EXECUTE oc(5, 'P6', 'ACTIVE');
SELECT generic_plans, custom_plans FROM pg_prepared_statements WHERE name = 'oc';
DEALLOCATE oc;
