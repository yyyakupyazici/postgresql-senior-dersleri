CREATE TABLE urun (
    id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ad    text NOT NULL,
    fiyat numeric(12,2) NOT NULL CHECK (fiyat >= 0),
    stok  int  NOT NULL CHECK (stok >= 0));

CREATE TABLE siparis (
    id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id       int    NOT NULL,
    urun_id         bigint NOT NULL REFERENCES urun,
    adet            int    NOT NULL CHECK (adet > 0),
    tutar           numeric(12,2) NOT NULL,
    idempotency_key uuid   NOT NULL,
    olusturma       timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (tenant_id, idempotency_key));
CREATE INDEX siparis_urun  ON siparis (urun_id);
CREATE INDEX siparis_liste ON siparis (tenant_id, olusturma DESC, id DESC);

CREATE TABLE outbox (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    aggregate_type text  NOT NULL,
    aggregate_id   text  NOT NULL,          -- Kafka message key: aynı siparişin event'leri sıralı gider
    type           text  NOT NULL,
    payload        jsonb NOT NULL,
    yayinlandi     timestamptz);
CREATE INDEX outbox_bekleyen ON outbox (id) WHERE yayinlandi IS NULL;

CREATE TABLE inbox (
    tuketici text   NOT NULL,
    event_id bigint NOT NULL,
    islendi  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (tuketici, event_id));

CREATE TABLE olcum (id bigint, cihaz int, deger double precision, ts timestamptz);

ALTER TABLE siparis ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_izolasyon ON siparis
    USING (tenant_id = (SELECT nullif(current_setting('app.tenant_id', true), '')::int))
    WITH CHECK (tenant_id = (SELECT nullif(current_setting('app.tenant_id', true), '')::int));
