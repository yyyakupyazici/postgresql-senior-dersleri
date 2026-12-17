-- Önce DROP: önceki deneme yarıda kaldıysa INVALID kalan index'i temizler.
-- "CREATE INDEX CONCURRENTLY IF NOT EXISTS" tek başına INVALID index'i "zaten var" sayıp geçerdi.
DROP INDEX CONCURRENTLY IF EXISTS orders_customer_created_idx;
CREATE INDEX CONCURRENTLY orders_customer_created_idx ON orders (customer_id, created_at);
