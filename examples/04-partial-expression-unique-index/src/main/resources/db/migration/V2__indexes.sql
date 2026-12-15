-- CONCURRENTLY: transaction dışında çalışır (bkz. V2__indexes.sql.conf, FlywayConfig).

-- Aktif kullanıcılar arasında büyük/küçük harf duyarsız tekil e-posta. Login sorgusunu da karşılar.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS app_user_email_active_uq
    ON app_user (lower(email)) WHERE deleted_at IS NULL;

-- Müşteri başına en fazla bir ACTIVE abonelik.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS subscription_one_active
    ON subscription (customer_id) WHERE status = 'ACTIVE';

-- İş kuyruğu: sadece bekleyen siparişler.
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_pending_created
    ON orders (created_at, id) WHERE status = 'PENDING';
