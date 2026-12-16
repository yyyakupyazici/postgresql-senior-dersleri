-- CONCURRENTLY: transaction dışında çalışır (bkz. V2__indexes.sql.conf, FlywayConfig).
CREATE INDEX CONCURRENTLY IF NOT EXISTS product_attrs_gin
    ON product USING gin (attrs jsonb_path_ops);
CREATE INDEX CONCURRENTLY IF NOT EXISTS product_name_trgm
    ON product USING gin (name gin_trgm_ops);
CREATE INDEX CONCURRENTLY IF NOT EXISTS event_ts_brin
    ON event USING brin (ts) WITH (pages_per_range = 16, autosummarize = on);
