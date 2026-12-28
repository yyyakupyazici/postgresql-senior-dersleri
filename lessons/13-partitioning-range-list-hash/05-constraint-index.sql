-- Ders 13 — Partition'lı tabloda PK/UNIQUE, index ve FK kuralları
SET search_path = ders13;
SET timezone = 'UTC';
\pset pager off
\set ON_ERROR_STOP 0

\echo '=== K1: PK partition key''i içermezse'
CREATE TABLE k1 (id bigint PRIMARY KEY, created_at timestamptz NOT NULL) PARTITION BY RANGE (created_at);

\echo '=== K2: Sadece id üzerinde UNIQUE index'
CREATE UNIQUE INDEX ON events (id);

\echo '=== K3: Global benzersizlik yok: aynı id iki farklı partition''a girebilir'
BEGIN;
INSERT INTO events VALUES (1, '2026-07-01 00:00+00', 1, 'ege', 'login', 'kopya');
SELECT tableoid::regclass, id, created_at FROM events WHERE id = 1;
ROLLBACK;

\echo '=== K4: Partition''lı tabloya FK (PG12+): referans veren tablo partition key''i de taşımalı'
CREATE TABLE event_notes_yanlis (
    note_id  bigint PRIMARY KEY,
    event_id bigint NOT NULL REFERENCES events (id)
);
CREATE TABLE event_notes (
    note_id          bigint PRIMARY KEY,
    event_id         bigint      NOT NULL,
    event_created_at timestamptz NOT NULL,
    FOREIGN KEY (event_id, event_created_at) REFERENCES events (id, created_at)
);
DROP TABLE IF EXISTS event_notes;

\echo '=== K5: Parent''ta index = partitioned index (relkind I); her partition''da bir kopya'
SELECT c.relname, c.relkind, count(i.inhrelid) AS partition_index_sayisi
FROM pg_class c LEFT JOIN pg_inherits i ON i.inhparent = c.oid
WHERE c.relname IN ('events_pkey', 'events_created_idx', 'events_customer_idx')
GROUP BY 1, 2 ORDER BY 1;

\echo '=== K6: Yeni partition açınca index''ler otomatik gelir'
CREATE TABLE events_2027_02 PARTITION OF events FOR VALUES FROM ('2027-02-01 00:00+00') TO ('2027-03-01 00:00+00');
SELECT indexrelid::regclass FROM pg_index WHERE indrelid = 'events_2027_02'::regclass ORDER BY 1;
DROP TABLE events_2027_02;

\echo '=== K7: Parent''ta CREATE INDEX CONCURRENTLY yapılamaz'
CREATE INDEX CONCURRENTLY events_type_idx ON events (event_type);
\echo '--- Doğru yol: ON ONLY parent (geçersiz) + her partition''da CONCURRENTLY + ATTACH'
CREATE INDEX events_type_idx ON ONLY events (event_type);
SELECT indisvalid FROM pg_index WHERE indexrelid = 'events_type_idx'::regclass;
DO $$ BEGIN RAISE NOTICE 'her partition için: CREATE INDEX CONCURRENTLY ... ; ALTER INDEX events_type_idx ATTACH PARTITION ...'; END $$;
DROP INDEX events_type_idx;
