\pset footer off
\echo '== 1. En az yetki: tablo sahibi, uygulama ve rapor rolleri ayrı'
CREATE ROLE uygulama LOGIN; CREATE ROLE rapor LOGIN;
GRANT USAGE ON SCHEMA app, lab TO uygulama, rapor;
GRANT SELECT, INSERT, UPDATE, DELETE ON orders, customer TO uygulama;
GRANT SELECT (id, tenant_id, city, region) ON customer TO rapor;   -- e-posta yok
ALTER ROLE rapor SET default_transaction_read_only = on;
ALTER ROLE rapor SET statement_timeout = '30s';
SET ROLE rapor;
\echo 'BEKLENEN hata: rapor rolü e-postayı göremez'
SELECT email FROM customer LIMIT 1;
RESET ROLE;

\echo '== 2. Row Level Security'
CREATE INDEX IF NOT EXISTS orders_liste ON orders (tenant_id, created_at DESC, id DESC);
ALTER TABLE orders ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_izolasyon ON orders TO uygulama
  USING (tenant_id = (SELECT nullif(current_setting('app.tenant_id', true), '')::int))
  WITH CHECK (tenant_id = (SELECT nullif(current_setting('app.tenant_id', true), '')::int));
SET ROLE uygulama;
SELECT count(*) AS "tenant ayarlanmamış → hiçbir satır" FROM orders;
BEGIN;
SELECT set_config('app.tenant_id', '7', true) AS tenant;
SELECT count(*) AS gorunen, count(DISTINCT tenant_id) AS kac_tenant FROM orders;
SELECT count(*) AS "WHERE tenant_id = 1 yazsa bile" FROM orders WHERE tenant_id = 1;
\echo 'BEKLENEN hata: başka tenant adına yazamaz'
INSERT INTO orders (customer_id, created_at, updated_at, tenant_id, status, total) VALUES (1, now(), now(), 1, 'NEW', 1);
ROLLBACK;
RESET ROLE;
SELECT count(*) AS "tablo sahibi / superuser RLS'i atlar" FROM orders;

\echo '== 3. RLS performansı: satır başına değil, sorgu başına bir kez hesapla'
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA lab TO uygulama;
CREATE FUNCTION tenant_yavas() RETURNS int LANGUAGE plpgsql VOLATILE AS $$ BEGIN RETURN nullif(current_setting('app.tenant_id', true), '')::int; END $$;
SET app.tenant_id = '7';
SET ROLE uygulama;
SELECT * FROM olc('(SELECT current_setting)', 'SELECT count(*) FROM orders');
RESET ROLE;
ALTER POLICY tenant_izolasyon ON orders USING (tenant_id = tenant_yavas());
SET ROLE uygulama;
SELECT * FROM olc('VOLATILE fonksiyon', 'SELECT count(*) FROM orders');
RESET ROLE; RESET app.tenant_id;

\echo '== 4. View, RLS''i sessizce deler'
CREATE VIEW v_orders AS SELECT * FROM orders;
CREATE VIEW v_orders_guvenli WITH (security_invoker = true) AS SELECT * FROM orders;
GRANT SELECT ON v_orders, v_orders_guvenli TO uygulama;
ALTER POLICY tenant_izolasyon ON orders USING (tenant_id = (SELECT nullif(current_setting('app.tenant_id', true), '')::int));
SET ROLE uygulama;
SET app.tenant_id = '7';
SELECT (SELECT count(*) FROM v_orders) AS normal_view, (SELECT count(*) FROM v_orders_guvenli) AS security_invoker;
RESET ROLE; RESET app.tenant_id;

\echo '== 5. Denetim izi: kim, neyi, ne zaman değiştirdi'
CREATE TABLE denetim (id bigint GENERATED ALWAYS AS IDENTITY, zaman timestamptz DEFAULT now(), kim text DEFAULT session_user, kullanici text DEFAULT current_setting('app.kullanici', true), tablo text, eski jsonb, yeni jsonb);
CREATE FUNCTION denetle() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = app, pg_temp AS $$
DECLARE e jsonb := to_jsonb(OLD); y jsonb := to_jsonb(NEW);
BEGIN   -- sadece değişen alanları sakla
  INSERT INTO denetim (tablo, eski, yeni)
  SELECT TG_TABLE_NAME, jsonb_object_agg(k.key, e->k.key), jsonb_object_agg(k.key, k.value) FROM jsonb_each(y) k WHERE e->k.key IS DISTINCT FROM k.value;
  RETURN NULL; END $$;
CREATE TRIGGER product_denetim AFTER UPDATE ON product FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*) EXECUTE FUNCTION denetle();
BEGIN; SET LOCAL app.kullanici = 'yakup'; UPDATE product SET price = 99.90 WHERE id = 1; COMMIT;
SELECT kim, kullanici, tablo, eski, yeni FROM denetim;

DROP VIEW v_orders, v_orders_guvenli; DROP POLICY tenant_izolasyon ON orders; ALTER TABLE orders DISABLE ROW LEVEL SECURITY; DROP FUNCTION tenant_yavas;
DROP TRIGGER product_denetim ON product; DROP FUNCTION denetle; DROP TABLE denetim; DROP OWNED BY uygulama, rapor; DROP ROLE uygulama, rapor;
