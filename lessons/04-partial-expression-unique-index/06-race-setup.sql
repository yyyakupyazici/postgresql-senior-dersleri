-- Ders 04 / 06 - "Önce kontrol et, sonra ekle" yarış durumu (pgbench ile)
--   psql    -h localhost -U postgres -d dersler -f 06-race-setup.sql
--   pgbench -h localhost -U postgres -d dersler -n -c 16 -j 2 -t 500 -f 06-race.pgbench
--   psql    -h localhost -U postgres -d dersler -f 06-race-check.sql
SET search_path = ders04;
DROP TABLE IF EXISTS sub_check, sub_uniq;
CREATE TABLE sub_check (id bigint GENERATED ALWAYS AS IDENTITY, customer_id int, status text);
CREATE INDEX ON sub_check (customer_id);                                  -- unique DEĞİL
CREATE TABLE sub_uniq (LIKE sub_check INCLUDING IDENTITY);
CREATE UNIQUE INDEX ON sub_uniq (customer_id) WHERE status = 'ACTIVE';    -- kural veritabanında
