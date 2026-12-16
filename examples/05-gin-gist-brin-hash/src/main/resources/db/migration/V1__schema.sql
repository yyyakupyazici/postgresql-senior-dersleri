-- İkisi de "trusted" extension (PG13+): veritabanında CREATE yetkisi olan kullanıcı kurabilir.
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE product (
    id    bigint PRIMARY KEY,
    name  text   NOT NULL,
    attrs jsonb  NOT NULL
);

-- EXCLUDE constraint CONCURRENTLY eklenemez; mümkünse tablo boşken tanımla.
CREATE TABLE booking (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int       NOT NULL,
    during  tstzrange NOT NULL CHECK (NOT isempty(during)),
    CONSTRAINT booking_no_overlap EXCLUDE USING gist (room_id WITH =, during WITH &&)
);

CREATE TABLE event (
    id        bigint      NOT NULL,
    device_id int         NOT NULL,
    ts        timestamptz NOT NULL,
    val       float8      NOT NULL
);
