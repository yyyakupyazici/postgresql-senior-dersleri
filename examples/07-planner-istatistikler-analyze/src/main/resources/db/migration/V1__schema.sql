CREATE TABLE payments (
    import_id int           NOT NULL,
    ref       text          NOT NULL,
    amount    numeric(12,2) NOT NULL
);
CREATE TABLE bank_lines (
    import_id int           NOT NULL,
    ref       text          NOT NULL,
    amount    numeric(12,2) NOT NULL
);
CREATE INDEX payments_import_idx   ON payments (import_id);
CREATE INDEX bank_lines_import_idx ON bank_lines (import_id);

CREATE TABLE orders (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    country text NOT NULL,
    city    text NOT NULL
);

-- Büyüyen tabloda varsayılan %10 çok geç kalır: %2 + 1000 satır değişince analiz et.
ALTER TABLE payments   SET (autovacuum_analyze_scale_factor = 0.02, autovacuum_analyze_threshold = 1000);
ALTER TABLE bank_lines SET (autovacuum_analyze_scale_factor = 0.02, autovacuum_analyze_threshold = 1000);
