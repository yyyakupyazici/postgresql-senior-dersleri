-- Prod'da index HER ZAMAN CONCURRENTLY ile eklenir: tabloya yazma kilidi (SHARE lock) almaz.
-- CONCURRENTLY transaction içinde çalışamaz; bu yüzden yanındaki
-- V2__orders_indexes.sql.conf dosyası Flyway'e "bu script'i transaction dışında çalıştır" der.
-- Kural: bir CONCURRENTLY migration'ında başka DDL/DML olmasın, her index ayrı statement.

-- Eşitlik (tenant_id) önde, aralık + sıralama (created_at) arkada.
-- Sondaki id: keyset pagination'ın tie-breaker'ı. ORDER BY created_at DESC, id DESC
-- index sırasıyla birebir aynı olmazsa planda Sort / Incremental Sort belirir.
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_tenant_created
    ON orders (tenant_id, created_at, id);

-- "Müşteri geçmişi" ekranının gösterdiği kolonlar INCLUDE'da: index-only scan
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_customer_cov
    ON orders (customer_id) INCLUDE (created_at, status, amount);
