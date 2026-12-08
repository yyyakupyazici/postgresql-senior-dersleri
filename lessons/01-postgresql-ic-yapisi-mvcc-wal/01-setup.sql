-- Ders 01 kurulum: pageinspect + pg_walinspect ile içeriye bakacağız
CREATE EXTENSION IF NOT EXISTS pageinspect;
CREATE EXTENSION IF NOT EXISTS pg_walinspect;   -- PostgreSQL 16+
CREATE EXTENSION IF NOT EXISTS pgstattuple;

DROP TABLE IF EXISTS accounts;
CREATE TABLE accounts (
    id       bigint PRIMARY KEY,
    owner    text   NOT NULL,
    balance  numeric(12,2) NOT NULL
);
-- autovacuum bu derste araya girmesin; demoyu biz yöneteceğiz
ALTER TABLE accounts SET (autovacuum_enabled = false);

INSERT INTO accounts
SELECT g, 'user_' || g, 1000
FROM generate_series(1, 100000) g;
ANALYZE accounts;
