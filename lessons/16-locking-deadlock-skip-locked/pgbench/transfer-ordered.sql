\set from random(1, 20)
\set to random(1, 20)
BEGIN;
SELECT id FROM ders16.accounts WHERE id IN (:from, :to) ORDER BY id FOR NO KEY UPDATE;
UPDATE ders16.accounts SET balance = balance - 1 WHERE id = :from;
SELECT pg_sleep(0.002);
UPDATE ders16.accounts SET balance = balance + 1 WHERE id = :to;
END;
