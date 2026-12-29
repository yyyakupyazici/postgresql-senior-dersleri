-- Ders 14 — 4. bölüm: dolu partition'lı tabloya yazmaları kilitlemeden index eklemek
-- \gexec kullanır: psql ile çalıştır.
\timing on
SET search_path = ders14;
SET timezone = 'UTC';

-- I1) Kestirme yol çalışmaz
CREATE INDEX CONCURRENTLY events_type_created_idx ON events (event_type, created_at);

-- I2) Düz CREATE INDEX: her partition'da SHARE lock = o süre boyunca INSERT/UPDATE/DELETE bekler
BEGIN;
CREATE INDEX events_type_created_idx ON events (event_type, created_at);
SELECT mode, count(*) AS tablo_sayisi FROM my_locks GROUP BY mode;
ROLLBACK;

-- I3) Doğru yol, adım 1: parent'ta "kabuk" index (sadece parent, anında, geçersiz başlar)
CREATE INDEX events_type_created_idx ON ONLY events (event_type, created_at);
SELECT indexrelid::regclass, indisvalid FROM pg_index WHERE indexrelid = 'events_type_created_idx'::regclass;

-- Adım 2: her partition'da CONCURRENTLY (transaction/DO bloğu içinde çalışmaz; \gexec tek tek çalıştırır)
SELECT format('CREATE INDEX CONCURRENTLY IF NOT EXISTS %I ON ders14.%I (event_type, created_at)',
              c.relname || '_type_created_idx', c.relname)
FROM pg_inherits h JOIN pg_class c ON c.oid = h.inhrelid
WHERE h.inhparent = 'events'::regclass
ORDER BY c.relname
\gexec

-- Adım 3a: yarısını bağla -> parent hâlâ geçersiz
SELECT format('ALTER INDEX ders14.events_type_created_idx ATTACH PARTITION ders14.%I', c.relname || '_type_created_idx')
FROM pg_inherits h JOIN pg_class c ON c.oid = h.inhrelid
WHERE h.inhparent = 'events'::regclass AND c.relname < 'events_2026_07'
ORDER BY c.relname
\gexec
SELECT indexrelid::regclass, indisvalid,
       (SELECT count(*) FROM pg_inherits WHERE inhparent = 'events_type_created_idx'::regclass) AS bagli
FROM pg_index WHERE indexrelid = 'events_type_created_idx'::regclass;

-- Adım 3b: kalanlar -> son ATTACH ile parent index geçerli olur
SELECT format('ALTER INDEX ders14.events_type_created_idx ATTACH PARTITION ders14.%I', c.relname || '_type_created_idx')
FROM pg_inherits h JOIN pg_class c ON c.oid = h.inhrelid
WHERE h.inhparent = 'events'::regclass AND c.relname >= 'events_2026_07'
ORDER BY c.relname
\gexec
SELECT indexrelid::regclass, indisvalid,
       (SELECT count(*) FROM pg_inherits WHERE inhparent = 'events_type_created_idx'::regclass) AS bagli
FROM pg_index WHERE indexrelid = 'events_type_created_idx'::regclass;

-- I4) Bundan sonra açılan partition index'i otomatik alır
CREATE TABLE events_2027_03 PARTITION OF events
  FOR VALUES FROM ('2027-03-01 00:00+00') TO ('2027-04-01 00:00+00');
SELECT indexrelid::regclass FROM pg_index WHERE indrelid = 'events_2027_03'::regclass ORDER BY 1;

-- I5) Yarıda kalmış CONCURRENTLY'den INVALID index kalmış mı? (rollout sonrası mutlaka kontrol et)
SELECT c.relname, i.indisvalid
FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
WHERE c.relnamespace = 'ders14'::regnamespace AND NOT i.indisvalid;
