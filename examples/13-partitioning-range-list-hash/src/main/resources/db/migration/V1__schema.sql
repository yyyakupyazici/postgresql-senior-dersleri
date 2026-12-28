-- Aylık RANGE partition'lı olay tablosu.
-- * Partition sınırları UTC ay başlarıdır; kolon timestamptz.
-- * PK partition key'i içermek zorunda: (id, created_at).
-- * DEFAULT partition bilerek YOK: sınır dışı satır hata versin, sessizce DEFAULT'a dolmasın.
CREATE TABLE events (
    id          bigint GENERATED ALWAYS AS IDENTITY,
    created_at  timestamptz NOT NULL,
    customer_id bigint      NOT NULL,
    event_type  text        NOT NULL,
    payload     text,
    PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

-- Parent'ta açılan index'ler her partition'a (sonradan açılanlara da) otomatik kopyalanır.
-- Tablo henüz boşken açıyoruz; dolu tabloda index ekleme yolu için ders 13 / K7.
CREATE INDEX events_customer_created_idx ON events (customer_id, created_at DESC);
CREATE INDEX events_type_created_idx     ON events (event_type, created_at);

-- Partition'ları Flyway değil PartitionMaintenance açar (her gün, N ay ileriye).
-- Böylece "Aralık'ta yılbaşı partition'ı yok" olayı migration unutulduğu için yaşanmaz.
