-- Ders 01 / Demo 2: HOT update ve fillfactor
DROP TABLE IF EXISTS accounts_ff;
CREATE TABLE accounts_ff (id bigint PRIMARY KEY, owner text NOT NULL, balance numeric(12,2) NOT NULL)
WITH (fillfactor = 80, autovacuum_enabled = false);
INSERT INTO accounts_ff SELECT g, 'user_' || g, 1000 FROM generate_series(1, 100000) g;

SELECT pg_stat_reset_single_table_counters('accounts_ff'::regclass);
SELECT pg_stat_reset_single_table_counters('accounts'::regclass);

-- index'li olmayan bir kolonu güncelliyoruz (balance) -> HOT adayı
UPDATE accounts_ff SET balance = balance + 1 WHERE id <= 10000;
UPDATE accounts    SET balance = balance + 1 WHERE id <= 10000;
SELECT pg_sleep(1);  -- istatistiklerin yazılması için kısa bekleme

SELECT relname, n_tup_upd, n_tup_hot_upd,
       round(100.0 * n_tup_hot_upd / nullif(n_tup_upd,0), 1) AS hot_orani_pct
FROM pg_stat_user_tables WHERE relname IN ('accounts', 'accounts_ff') ORDER BY relname;
