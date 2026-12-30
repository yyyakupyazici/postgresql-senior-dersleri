-- Ders 15 — Alıştırma: toplantı odası rezervasyonu (çözüm: 06-alistirma-cozum.sql)
SET search_path = ders15, public;
DROP TABLE IF EXISTS room_bookings;
CREATE TABLE room_bookings (
    id        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id   int         NOT NULL,
    starts_at timestamptz NOT NULL,
    ends_at   timestamptz NOT NULL CHECK (ends_at > starts_at)
);
-- 50 oda x 2000 saatlik geçmiş rezervasyon
INSERT INTO room_bookings (room_id, starts_at, ends_at)
SELECT r, timestamptz '2026-01-01 08:00+03' + h * interval '2 hours',
          timestamptz '2026-01-01 09:00+03' + h * interval '2 hours'
FROM generate_series(1, 50) r, generate_series(0, 1999) h;
CREATE INDEX ON room_bookings (room_id, starts_at);
ANALYZE room_bookings;

-- Uygulamanın yaptığı (her iki oturum için):
--   SELECT count(*) FROM room_bookings
--    WHERE room_id = 1 AND tstzrange(starts_at, ends_at) && tstzrange('2027-01-05 10:00+03','2027-01-05 11:00+03');
--   -- 0 ise:
--   INSERT INTO room_bookings (room_id, starts_at, ends_at) VALUES (1, '2027-01-05 10:00+03', '2027-01-05 11:00+03');
-- 1) Bunu READ COMMITTED'da iki oturumla (dblink) yap, çift rezervasyonu göster.
-- 2) SERIALIZABLE ile tekrarla.
-- 3) Bonus: izolasyona dokunmadan constraint ile garanti et.
