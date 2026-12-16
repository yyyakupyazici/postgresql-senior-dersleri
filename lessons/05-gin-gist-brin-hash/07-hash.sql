-- Ders 05 - Hash index
SET search_path = ders05, public;
DROP INDEX IF EXISTS session_hash, session_btree;
SELECT token AS tok FROM session WHERE user_id = 4711 \gset

\echo '--- 1) B-tree'
CREATE INDEX session_btree ON session (token);
EXPLAIN (ANALYZE, BUFFERS) SELECT user_id FROM session WHERE token = :'tok';
DROP INDEX session_btree;
\echo '--- 2) Hash'
CREATE INDEX session_hash ON session USING hash (token);
EXPLAIN (ANALYZE, BUFFERS) SELECT user_id FROM session WHERE token = :'tok';
\echo '--- 3) Yapamadıkları'
EXPLAIN SELECT user_id FROM session WHERE token > :'tok' ORDER BY token LIMIT 10;
CREATE UNIQUE INDEX ON session USING hash (token);
CREATE INDEX ON session USING hash (token, user_id);
\echo '--- 4) Boyut'
CREATE INDEX session_btree ON session (token);
CREATE INDEX session_uid_btree ON session (user_id);
CREATE INDEX session_uid_hash  ON session USING hash (user_id);
SELECT relname, pg_size_pretty(pg_relation_size(oid)) AS boyut FROM pg_class WHERE relname LIKE 'session\_%' ORDER BY 1;
DROP INDEX session_uid_btree, session_uid_hash;
