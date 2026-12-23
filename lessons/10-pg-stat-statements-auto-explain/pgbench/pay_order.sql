-- Yazma trafiği: sipariş ödendi
\set oid random(1, 1000000)
UPDATE ders10.orders SET status = 'PAID' WHERE id = :oid;
