-- (customer_id, created_at) aynı aramaları karşılıyor. Prod'da V2 ile aynı sürümde değil,
-- yeni index'in kullanıldığını izledikten sonra ayrı bir sürümde çıkar.
DROP INDEX CONCURRENTLY IF EXISTS orders_customer_idx;
