-- Ders 15 — kurulum. psql -h localhost -U postgres -d dersler -f 01-setup.sql
-- İkinci oturumu taklit etmek için dblink kullanıyoruz (postgres:17 imajında contrib hazır).
\set ON_ERROR_STOP on
CREATE EXTENSION IF NOT EXISTS dblink;
DROP SCHEMA IF EXISTS ders15 CASCADE;
CREATE SCHEMA ders15;
SET search_path = ders15;

-- 1) Hesaplar: 200.000 hesap, bakiyeler 0..9.999
CREATE TABLE accounts (
    id        bigint PRIMARY KEY,
    owner     text   NOT NULL,
    branch    int    NOT NULL,
    balance   numeric(12,2) NOT NULL CHECK (balance >= 0),
    version   int    NOT NULL DEFAULT 0
);
INSERT INTO accounts (id, owner, branch, balance)
SELECT g, 'musteri-' || g, 1 + g % 50, (g * 7919) % 10000
FROM generate_series(1, 200000) g;

-- 2) Nöbet çizelgesi (write skew klasiği): 20.000 vardiya x 2 doktor = 40.000 satır.
--    İş kuralı: her vardiyada EN AZ BİR doktor nöbette olmalı. Bu kural constraint ile ifade edilemiyor.
CREATE TABLE on_call (
    id        bigint  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    shift_id  int     NOT NULL,
    doctor    text    NOT NULL,
    on_duty   boolean NOT NULL DEFAULT true
);                                          -- bilerek: shift_id üzerinde index YOK (03'te ekliyoruz)
INSERT INTO on_call (shift_id, doctor)
SELECT s, d FROM generate_series(1, 20000) s, unnest(ARRAY['alice','bob']) d;

-- 3) Sayaç (lost update demosu için)
CREATE TABLE counters (name text PRIMARY KEY, value bigint NOT NULL);
INSERT INTO counters VALUES ('stok-urun-42', 0);

VACUUM ANALYZE accounts, on_call, counters;

SELECT relname, n_live_tup, pg_size_pretty(pg_total_relation_size(relid)) AS boyut
FROM pg_stat_user_tables WHERE schemaname = 'ders15' ORDER BY relname;
SHOW default_transaction_isolation;
