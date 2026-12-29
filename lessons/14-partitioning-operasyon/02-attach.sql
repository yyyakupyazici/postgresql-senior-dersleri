-- Ders 14 — 2. bölüm: yeni partition'ı ATTACH ile bağlamak, CHECK hilesi, lock seviyeleri
\timing on
SET search_path = ders14;
SET timezone = 'UTC';

-- Lock'ları okumak için yardımcı view (sadece kendi oturumum, ders14 tabloları)
CREATE OR REPLACE VIEW my_locks AS
SELECT c.relname, l.mode, l.granted
FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
WHERE l.pid = pg_backend_pid() AND c.relnamespace = 'ders14'::regnamespace
  AND c.relkind IN ('r','p')
ORDER BY 1, 2;

-- A1) Ocak 2027'yi ayrı tablo olarak hazırla ve doldur (parent'a hiç dokunmadan)
DROP TABLE IF EXISTS events_2027_01, events_2027_02, events_default;
CREATE TABLE events_2027_01 (LIKE events INCLUDING DEFAULTS INCLUDING CONSTRAINTS);
INSERT INTO events_2027_01
SELECT g, timestamptz '2027-01-01 00:00+00' + (g - 3000000) * interval '12 seconds',
       1 + (random() * 99999)::int, 'view', md5(g::text) || md5((g + 1)::text)
FROM generate_series(3000000, 3000000 + 223199) g;        -- 223.200 satır = 31 gün
ANALYZE events_2027_01;

-- (a) index yok, CHECK yok: ATTACH tabloyu tarar + eksik index'leri lock altında kurar
BEGIN;
ALTER TABLE events ATTACH PARTITION events_2027_01
  FOR VALUES FROM ('2027-01-01 00:00+00') TO ('2027-02-01 00:00+00');
ROLLBACK;

-- (b) index'ler önceden var (PK için sadece UNIQUE index), CHECK yok
CREATE UNIQUE INDEX events_2027_01_pk_idx ON events_2027_01 (id, created_at);
CREATE INDEX ON events_2027_01 (created_at);
CREATE INDEX ON events_2027_01 (customer_id);
SET client_min_messages = debug1;   -- ATTACH'in ne kurduğunu ve tarayıp taramadığını DEBUG1 mesajları söyler
BEGIN;
ALTER TABLE events ATTACH PARTITION events_2027_01
  FOR VALUES FROM ('2027-01-01 00:00+00') TO ('2027-02-01 00:00+00');
ROLLBACK;
RESET client_min_messages;

-- (c) UNIQUE index'i gerçek PK constraint'ine çevir + partition sınırıyla birebir aynı CHECK
ALTER TABLE events_2027_01 ADD CONSTRAINT events_2027_01_pkey PRIMARY KEY USING INDEX events_2027_01_pk_idx;
ALTER TABLE events_2027_01 ADD CONSTRAINT events_2027_01_bound
  CHECK (created_at >= '2027-01-01 00:00+00' AND created_at < '2027-02-01 00:00+00');
SET client_min_messages = debug1;
BEGIN;
ALTER TABLE events ATTACH PARTITION events_2027_01
  FOR VALUES FROM ('2027-01-01 00:00+00') TO ('2027-02-01 00:00+00');
RESET client_min_messages;
SELECT * FROM my_locks;                 -- parent'ta hangi lock?
COMMIT;
ALTER TABLE events_2027_01 DROP CONSTRAINT events_2027_01_bound;   -- artık partition constraint'i var, gereksiz

-- Hazır index'ler parent index'lerine bağlandı mı? (yeni index kurulmadı)
SELECT i.relname AS partition_index, p.relname AS parent_index
FROM pg_inherits h JOIN pg_class i ON i.oid = h.inhrelid JOIN pg_class p ON p.oid = h.inhparent
WHERE i.relname LIKE 'events_2027_01%' ORDER BY 1;

-- A2) Karşılaştırma: CREATE TABLE ... PARTITION OF ve DETACH hangi lock'u ister?
BEGIN;
CREATE TABLE events_2027_02 PARTITION OF events
  FOR VALUES FROM ('2027-02-01 00:00+00') TO ('2027-03-01 00:00+00');
SELECT * FROM my_locks WHERE relname = 'events';
ROLLBACK;

BEGIN;
ALTER TABLE events DETACH PARTITION events_2026_01;
SELECT * FROM my_locks WHERE relname IN ('events','events_2026_01');
ROLLBACK;

-- A3) DEFAULT partition varsa: ATTACH, DEFAULT'u da tarar
CREATE TABLE events_default PARTITION OF events DEFAULT;
INSERT INTO events_default                 -- "geç gelen" Şubat 2027 olayları DEFAULT'a düştü
SELECT g, timestamptz '2027-02-01 00:00+00' + (g - 4000000) * interval '12 seconds',
       1, 'view', 'late'
FROM generate_series(4000000, 4000000 + 199999) g;
CREATE TABLE events_2027_02 (LIKE events INCLUDING DEFAULTS);
ALTER TABLE events_2027_02 ADD CONSTRAINT b CHECK (created_at >= '2027-02-01 00:00+00' AND created_at < '2027-03-01 00:00+00');
ALTER TABLE events ATTACH PARTITION events_2027_02
  FOR VALUES FROM ('2027-02-01 00:00+00') TO ('2027-03-01 00:00+00');   -- HATA beklenir
-- Çözüm: DEFAULT'taki satırları yeni partition'a taşı, sonra bağla (tek transaction)
BEGIN;
SET LOCAL lock_timeout = '2s';
WITH moved AS (DELETE FROM events_default
               WHERE created_at >= '2027-02-01 00:00+00' AND created_at < '2027-03-01 00:00+00'
               RETURNING *)
INSERT INTO events_2027_02 SELECT * FROM moved;
ALTER TABLE events ATTACH PARTITION events_2027_02
  FOR VALUES FROM ('2027-02-01 00:00+00') TO ('2027-03-01 00:00+00');
COMMIT;
ALTER TABLE events_2027_02 DROP CONSTRAINT b;
SELECT tableoid::regclass, count(*) FROM events WHERE created_at >= '2027-01-01' GROUP BY 1 ORDER BY 1;
DROP TABLE events_default;
