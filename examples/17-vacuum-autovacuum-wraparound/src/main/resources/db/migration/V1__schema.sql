-- Sık güncellenen tablo: HOT için fillfactor, büyüyeceği için per-table autovacuum eşiği
CREATE TABLE sessions (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id    bigint      NOT NULL,
    token      text        NOT NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    last_seen  timestamptz NOT NULL DEFAULT now(),   -- İNDEKSLEME: her istekte güncelleniyor, index HOT'u öldürür
    hits       int         NOT NULL DEFAULT 0
) WITH (
    fillfactor = 90,
    autovacuum_vacuum_scale_factor = 0.02,
    autovacuum_vacuum_threshold = 1000,
    autovacuum_analyze_scale_factor = 0.02
);
CREATE INDEX sessions_user_idx ON sessions (user_id);
CREATE INDEX sessions_created_idx ON sessions (created_at);   -- purge sorgusu için (created_at güncellenmez)

-- Append-only audit tablosu: PG13+ insert tetiklemesi; index-only scan'ler için VM'yi taze tut
CREATE TABLE audit_log (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    actor_id   bigint      NOT NULL,
    action     text        NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
) WITH (
    autovacuum_vacuum_insert_scale_factor = 0.01,
    autovacuum_vacuum_insert_threshold = 10000
);
CREATE INDEX audit_log_actor_created_idx ON audit_log (actor_id, created_at);
