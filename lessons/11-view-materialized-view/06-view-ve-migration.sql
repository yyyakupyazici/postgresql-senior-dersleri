-- Ders 11 — 6. View'lar ve şema migration'ları (Flyway'de sürpriz olmasın)
SET search_path = ders11;
CREATE TABLE IF NOT EXISTS t_demo (id bigint PRIMARY KEY, amount numeric(10,2));
CREATE OR REPLACE VIEW v_demo AS SELECT * FROM t_demo;

\echo '--- A: SELECT * view oluşturulurken açılır; sonradan eklenen kolon view''da yok'
ALTER TABLE t_demo ADD COLUMN note text;
SELECT column_name FROM information_schema.columns WHERE table_schema = 'ders11' AND table_name = 'v_demo';

\echo '--- B: view''ın kullandığı kolonun tipi değiştirilemez'
ALTER TABLE t_demo ALTER COLUMN amount TYPE numeric(14,2);

\echo '--- C: CREATE OR REPLACE VIEW sadece sona kolon ekleyebilir'
CREATE OR REPLACE VIEW v_demo AS SELECT id, note, amount FROM t_demo;
CREATE OR REPLACE VIEW v_demo AS SELECT id, amount, note FROM t_demo;

\echo '--- D: matview için OR REPLACE yok; WITH NO DATA ile oluşturulan matview okunamaz'
CREATE MATERIALIZED VIEW mv_demo AS SELECT * FROM t_demo WITH NO DATA;
SELECT * FROM mv_demo;
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_demo;

DROP MATERIALIZED VIEW mv_demo;
DROP VIEW v_demo;
DROP TABLE t_demo;
