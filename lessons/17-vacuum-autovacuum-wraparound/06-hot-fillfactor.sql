-- Ders 17 — Bölüm 6: HOT update ve fillfactor: VACUUM'a daha az iş bırakmak
\timing on
SET search_path = ders17, public;

-- İki özdeş "bakiye" tablosu: biri fillfactor 100 (varsayılan), biri 85
DROP TABLE IF EXISTS wallet_ff100, wallet_ff85;
CREATE TABLE wallet_ff100 (id int PRIMARY KEY, user_id int NOT NULL, balance numeric NOT NULL, updated_at timestamptz NOT NULL)
  WITH (autovacuum_enabled = false);
CREATE TABLE wallet_ff85 (LIKE wallet_ff100 INCLUDING ALL) WITH (fillfactor = 85, autovacuum_enabled = false);
INSERT INTO wallet_ff100 SELECT g, g, 100, now() FROM generate_series(1, 200000) g;
INSERT INTO wallet_ff85  SELECT g, g, 100, now() FROM generate_series(1, 200000) g;
CREATE INDEX ON wallet_ff100 (user_id);
CREATE INDEX ON wallet_ff85  (user_id);

-- Her satırı bir kez güncelle (index'li kolona dokunmadan)
UPDATE wallet_ff100 SET balance = balance + 1, updated_at = now();
UPDATE wallet_ff85  SET balance = balance + 1, updated_at = now();
SELECT pg_stat_force_next_flush();

SELECT relname, n_tup_upd, n_tup_hot_upd, round(100.0 * n_tup_hot_upd / n_tup_upd, 1) AS hot_pct,
       pg_size_pretty(pg_table_size(relid)) AS tablo, pg_size_pretty(pg_indexes_size(relid)) AS indexler
FROM pg_stat_user_tables WHERE relname LIKE 'wallet_ff%' ORDER BY relname;

-- Aynı şey ama index'li kolonu (updated_at) güncelleyen bir index varsa HOT imkânsız:
CREATE INDEX ON wallet_ff85 (updated_at);
SELECT pg_stat_reset_single_table_counters('wallet_ff85'::regclass);
VACUUM wallet_ff85;
UPDATE wallet_ff85 SET balance = balance + 1, updated_at = now();
SELECT pg_stat_force_next_flush();
SELECT relname, n_tup_upd, n_tup_hot_upd, pg_size_pretty(pg_indexes_size(relid)) AS indexler
FROM pg_stat_user_tables WHERE relname = 'wallet_ff85';
